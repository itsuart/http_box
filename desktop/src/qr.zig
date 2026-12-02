//! Minimal QR Code encoder (byte mode, error correction level M).
//!
//! Ported from the well-known algorithm used by Nayuki's QR Code generator.
//! Supports versions 1 through 40, so arbitrary URLs fit.

const std = @import("std");
const Allocator = std.mem.Allocator;

const max_version = 40;
/// Two-bit error correction indicator written into the format information.
/// L=1, M=0, Q=3, H=2.
const ecc_format_bits_m: u32 = 0;

/// Error correction codewords per block, indexed by version, for level M.
const ecc_codewords_per_block = [max_version + 1]u8{
    0,
    10,
    16,
    26,
    18,
    24,
    16,
    18,
    22,
    22,
    26,
    30,
    22,
    22,
    24,
    24,
    28,
    28,
    26,
    26,
    26,
    26,
    28,
    28,
    28,
    28,
    28,
    28,
    28,
    28,
    28,
    28,
    28,
    28,
    28,
    28,
    28,
    28,
    28,
    28,
    28,
};

/// Number of error correction blocks, indexed by version, for level M.
const num_blocks_per_version = [max_version + 1]u8{
    0,
    1,
    1,
    1,
    2,
    2,
    4,
    4,
    4,
    5,
    5,
    5,
    8,
    9,
    9,
    10,
    10,
    11,
    13,
    14,
    16,
    17,
    17,
    18,
    20,
    21,
    23,
    25,
    26,
    28,
    29,
    31,
    33,
    35,
    37,
    38,
    40,
    43,
    45,
    47,
    49,
};

pub const EncodeError = error{ DataTooLong, OutOfMemory };

pub const QrCode = struct {
    version: u8,
    size: usize,
    modules: []bool,
    functions: []bool,

    pub fn deinit(self: *QrCode, gpa: Allocator) void {
        gpa.free(self.modules);
        gpa.free(self.functions);
        self.* = undefined;
    }

    fn setFunction(self: *QrCode, x: usize, y: usize, dark: bool) void {
        const i = y * self.size + x;
        self.modules[i] = dark;
        self.functions[i] = true;
    }

    fn drawFunctionPatterns(self: *QrCode) void {
        const size = self.size;

        // Timing patterns.
        for (0..size) |i| {
            self.setFunction(6, i, i % 2 == 0);
            self.setFunction(i, 6, i % 2 == 0);
        }

        // Finder patterns (with separators).
        self.drawFinder(3, 3);
        self.drawFinder(size - 4, 3);
        self.drawFinder(3, size - 4);

        // Alignment patterns.
        if (self.version >= 2) {
            var pos: [7]usize = undefined;
            const num = self.version / 7 + 2;
            const step: usize = if (self.version == 32)
                26
            else
                (@as(usize, self.version) * 4 + num * 2 + 1) / (num * 2 - 2) * 2;
            pos[0] = 6;
            var p = size - 7;
            var idx = num - 1;
            while (idx >= 1) : (idx -= 1) {
                pos[idx] = p;
                p -= step;
            }
            for (0..num) |i| {
                for (0..num) |j| {
                    if ((i == 0 and j == 0) or
                        (i == 0 and j == num - 1) or
                        (i == num - 1 and j == 0)) continue;
                    self.drawAlignment(pos[i], pos[j]);
                }
            }
        }

        self.drawFormatBits(0);
        self.drawVersion();
    }

    fn drawFinderPattern(self: *QrCode, cx: i32, cy: i32) void {
        var dy: i32 = -4;
        while (dy <= 4) : (dy += 1) {
            var dx: i32 = -4;
            while (dx <= 4) : (dx += 1) {
                const x = cx + dx;
                const y = cy + dy;
                if (x < 0 or y < 0 or x >= @as(i32, @intCast(self.size)) or
                    y >= @as(i32, @intCast(self.size))) continue;
                const dist = @max(@abs(dx), @abs(dy));
                self.setFunction(@intCast(x), @intCast(y), dist != 2 and dist != 4);
            }
        }
    }

    fn drawFinder(self: *QrCode, cx: usize, cy: usize) void {
        self.drawFinderPattern(@intCast(cx), @intCast(cy));
    }

    fn drawAlignment(self: *QrCode, cx: usize, cy: usize) void {
        var dy: i32 = -2;
        while (dy <= 2) : (dy += 1) {
            var dx: i32 = -2;
            while (dx <= 2) : (dx += 1) {
                const dist = @max(@abs(dx), @abs(dy));
                self.setFunction(
                    @intCast(@as(i32, @intCast(cx)) + dx),
                    @intCast(@as(i32, @intCast(cy)) + dy),
                    dist != 1,
                );
            }
        }
    }

    fn drawFormatBits(self: *QrCode, mask: u3) void {
        const data: u32 = (ecc_format_bits_m << 3) | mask;
        var rem: u32 = data;
        for (0..10) |_| rem = (rem << 1) ^ ((rem >> 9) * 0x537);
        const bits: u32 = (data << 10 | rem) ^ 0x5412;

        for (0..6) |i| self.setFunction(8, i, bitAt(bits, i));
        self.setFunction(8, 7, bitAt(bits, 6));
        self.setFunction(8, 8, bitAt(bits, 7));
        self.setFunction(7, 8, bitAt(bits, 8));
        for (9..15) |i| self.setFunction(14 - i, 8, bitAt(bits, i));

        for (0..8) |i| self.setFunction(self.size - 1 - i, 8, bitAt(bits, i));
        for (8..15) |i| self.setFunction(8, self.size - 15 + i, bitAt(bits, i));
        self.setFunction(8, self.size - 8, true);
    }

    fn drawVersion(self: *QrCode) void {
        if (self.version < 7) return;
        var rem: u32 = self.version;
        for (0..12) |_| rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
        const bits: u32 = (@as(u32, self.version) << 12) | rem;

        for (0..18) |i| {
            const bit = bitAt(bits, i);
            const a = self.size - 11 + i % 3;
            const b = i / 3;
            self.setFunction(a, b, bit);
            self.setFunction(b, a, bit);
        }
    }

    fn drawCodewords(self: *QrCode, data: []const u8) void {
        var i: usize = 0;
        var right: i32 = @as(i32, @intCast(self.size)) - 1;
        while (right >= 1) : (right -= 2) {
            if (right == 6) right = 5;
            var vert: i32 = 0;
            while (vert < @as(i32, @intCast(self.size))) : (vert += 1) {
                var j: i32 = 0;
                while (j < 2) : (j += 1) {
                    const x: usize = @intCast(right - j);
                    const upward = ((right + 1) & 2) == 0;
                    const y: usize = @intCast(if (upward)
                        @as(i32, @intCast(self.size)) - 1 - vert
                    else
                        vert);
                    const idx = y * self.size + x;
                    if (!self.functions[idx] and i < data.len * 8) {
                        const byte = data[i >> 3];
                        const shift: u3 = @intCast(7 - (i & 7));
                        self.modules[idx] = ((byte >> shift) & 1) != 0;
                        i += 1;
                    }
                }
            }
        }
    }

    fn applyMask(self: *QrCode, mask: u3) void {
        for (0..self.size) |y| {
            for (0..self.size) |x| {
                const idx = y * self.size + x;
                if (self.functions[idx]) continue;
                const invert = switch (mask) {
                    0 => (x + y) % 2 == 0,
                    1 => y % 2 == 0,
                    2 => x % 3 == 0,
                    3 => (x + y) % 3 == 0,
                    4 => (x / 3 + y / 2) % 2 == 0,
                    5 => (x * y) % 2 + (x * y) % 3 == 0,
                    6 => ((x * y) % 2 + (x * y) % 3) % 2 == 0,
                    7 => ((x + y) % 2 + (x * y) % 3) % 2 == 0,
                };
                if (invert) self.modules[idx] = !self.modules[idx];
            }
        }
    }

    fn penalty(self: *const QrCode) u32 {
        const size = self.size;
        const qrsize: i32 = @intCast(size);
        var score: u32 = 0;

        // N1 and N3: runs of same-colored modules and finder-like patterns.
        for (0..size) |y| {
            var run_color = false;
            var run_len: i32 = 0;
            var history: [7]i32 = @splat(0);
            for (0..size) |x| {
                const color = self.modules[y * size + x];
                if (color == run_color) {
                    run_len += 1;
                    if (run_len == 5) score += 3 else if (run_len > 5) score += 1;
                } else {
                    finderPenaltyAddHistory(run_len, &history, qrsize);
                    if (!run_color) score += @intCast(finderPenaltyCountPatterns(&history) * 40);
                    run_color = color;
                    run_len = 1;
                }
            }
            score += @intCast(finderPenaltyTerminateAndCount(run_color, run_len, &history, qrsize) * 40);
        }
        for (0..size) |x| {
            var run_color = false;
            var run_len: i32 = 0;
            var history: [7]i32 = @splat(0);
            for (0..size) |y| {
                const color = self.modules[y * size + x];
                if (color == run_color) {
                    run_len += 1;
                    if (run_len == 5) score += 3 else if (run_len > 5) score += 1;
                } else {
                    finderPenaltyAddHistory(run_len, &history, qrsize);
                    if (!run_color) score += @intCast(finderPenaltyCountPatterns(&history) * 40);
                    run_color = color;
                    run_len = 1;
                }
            }
            score += @intCast(finderPenaltyTerminateAndCount(run_color, run_len, &history, qrsize) * 40);
        }

        // N2: 2x2 blocks of the same color.
        for (0..size - 1) |y| {
            for (0..size - 1) |x| {
                const c = self.modules[y * size + x];
                if (c == self.modules[y * size + x + 1] and
                    c == self.modules[(y + 1) * size + x] and
                    c == self.modules[(y + 1) * size + x + 1])
                {
                    score += 3;
                }
            }
        }

        // N4: deviation from a 50% dark ratio.
        var dark: i64 = 0;
        for (self.modules) |m| {
            if (m) dark += 1;
        }
        const total: i64 = @intCast(size * size);
        var k: i64 = 0;
        while (k <= 9) : (k += 1) {
            if (dark * 100 >= (45 - 5 * k) * total and
                dark * 100 <= (55 + 5 * k) * total)
            {
                score += @intCast(k * 10);
                break;
            }
        }

        return score;
    }
};

fn finderPenaltyAddHistory(current_run_length: i32, history: *[7]i32, qrsize: i32) void {
    var len = current_run_length;
    if (history[0] == 0) len += qrsize;
    std.mem.copyBackwards(i32, history[1..], history[0..6]);
    history[0] = len;
}

fn finderPenaltyCountPatterns(history: *const [7]i32) i32 {
    const n = history[1];
    const core = n > 0 and history[2] == n and history[3] == n * 3 and
        history[4] == n and history[5] == n;
    const first: i32 = @intFromBool(core and history[0] >= n * 4 and history[6] >= n);
    const second: i32 = @intFromBool(core and history[6] >= n * 4 and history[0] >= n);
    return first + second;
}

fn finderPenaltyTerminateAndCount(
    current_run_color: bool,
    current_run_length: i32,
    history: *[7]i32,
    qrsize: i32,
) i32 {
    var len = current_run_length;
    if (current_run_color) {
        finderPenaltyAddHistory(len, history, qrsize);
        len = 0;
    }
    len += qrsize;
    finderPenaltyAddHistory(len, history, qrsize);
    return finderPenaltyCountPatterns(history);
}

pub fn encode(gpa: Allocator, text: []const u8) EncodeError!QrCode {
    return encodeWithMask(gpa, text, null);
}

/// Like `encode`, but forces a specific mask when provided.
pub fn encodeWithMask(gpa: Allocator, text: []const u8, forced_mask: ?u3) EncodeError!QrCode {
    var version: u8 = undefined;
    var found = false;
    for (1..max_version + 1) |v| {
        const needed: usize = 4 + char_count_bits(v) + text.len * 8;
        if (needed <= numDataCodewords(v) * 8) {
            version = @intCast(v);
            found = true;
            break;
        }
    }
    if (!found) return error.DataTooLong;

    // Build the data bit stream.
    var bits: std.ArrayList(u8) = .empty;
    defer bits.deinit(gpa);

    try appendBits(&bits, gpa, 0b0100, 4);
    try appendBits(&bits, gpa, text.len, char_count_bits(version));
    for (text) |b| try appendBits(&bits, gpa, b, 8);

    const capacity_bits = numDataCodewords(version) * 8;
    const terminator = @min(4, capacity_bits - bits.items.len);
    for (0..terminator) |_| try bits.append(gpa, 0);
    while (bits.items.len % 8 != 0) try bits.append(gpa, 0);

    var pad: u8 = 0xEC;
    while (bits.items.len < capacity_bits) {
        try appendBits(&bits, gpa, pad, 8);
        pad ^= 0xEC ^ 0x11;
    }

    const data_codewords = numDataCodewords(version);
    const data = try gpa.alloc(u8, data_codewords);
    defer gpa.free(data);
    for (0..data_codewords) |i| {
        var b: u8 = 0;
        for (0..8) |j| b = (b << 1) | bits.items[i * 8 + j];
        data[i] = b;
    }

    const codewords = try interleave(gpa, version, data);
    defer gpa.free(codewords);

    const size = @as(usize, version) * 4 + 17;
    const module_count = size * size;
    const modules = try gpa.alloc(bool, module_count);
    errdefer gpa.free(modules);
    const functions = try gpa.alloc(bool, module_count);
    errdefer gpa.free(functions);
    @memset(modules, false);
    @memset(functions, false);

    var qr: QrCode = .{
        .version = version,
        .size = size,
        .modules = modules,
        .functions = functions,
    };

    qr.drawFunctionPatterns();
    qr.drawCodewords(codewords);

    if (forced_mask) |m| {
        qr.applyMask(m);
        qr.drawFormatBits(m);
    } else {
        var best_mask: u3 = 0;
        var best_score: u32 = std.math.maxInt(u32);
        var mask: u3 = 0;
        while (true) {
            qr.applyMask(mask);
            qr.drawFormatBits(mask);
            const score = qr.penalty();
            if (score < best_score) {
                best_score = score;
                best_mask = mask;
            }
            qr.applyMask(mask);
            if (mask == 7) break;
            mask += 1;
        }
        qr.applyMask(best_mask);
        qr.drawFormatBits(best_mask);
    }

    return qr;
}

/// Renders the QR code as an inline SVG document.
pub fn renderSvg(gpa: Allocator, qr: *const QrCode, pixel_size: usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    const border = 4;
    const dim = qr.size + 2 * border;

    try out.print(
        gpa,
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 {d} {d}\" " ++
            "width=\"{d}\" height=\"{d}\" shape-rendering=\"crispEdges\" role=\"img\" " ++
            "aria-label=\"QR code\">" ++
            "<rect width=\"100%\" height=\"100%\" fill=\"#fff\"/><g fill=\"#000\">",
        .{ dim, dim, pixel_size, pixel_size },
    );

    for (0..qr.size) |y| {
        var x: usize = 0;
        while (x < qr.size) {
            if (!qr.modules[y * qr.size + x]) {
                x += 1;
                continue;
            }
            const start = x;
            while (x < qr.size and qr.modules[y * qr.size + x]) x += 1;
            try out.print(
                gpa,
                "<rect x=\"{d}\" y=\"{d}\" width=\"{d}\" height=\"1\"/>",
                .{ start + border, y + border, x - start },
            );
        }
    }

    try out.appendSlice(gpa, "</g></svg>");
    return out.toOwnedSlice(gpa);
}

fn bitAt(x: u32, i: usize) bool {
    const shift: u5 = @intCast(i);
    return (x >> shift) & 1 != 0;
}

fn appendBits(list: *std.ArrayList(u8), gpa: Allocator, value: usize, count: usize) !void {
    var i = count;
    while (i > 0) {
        i -= 1;
        const shift: u6 = @intCast(i);
        try list.append(gpa, @intCast((value >> shift) & 1));
    }
}

fn char_count_bits(version: usize) usize {
    return if (version <= 9) 8 else 16;
}

fn numRawDataModules(version: usize) usize {
    var result = (16 * version + 128) * version + 64;
    if (version >= 2) {
        const num_align = version / 7 + 2;
        result -= (25 * num_align - 10) * num_align - 55;
        if (version >= 7) result -= 36;
    }
    return result;
}

fn numDataCodewords(version: usize) usize {
    const raw = numRawDataModules(version) / 8;
    return raw - @as(usize, ecc_codewords_per_block[version]) * num_blocks_per_version[version];
}

fn interleave(gpa: Allocator, version: u8, data: []const u8) ![]u8 {
    const v: usize = version;
    const blocks: usize = num_blocks_per_version[v];
    const ecc_len: usize = ecc_codewords_per_block[v];
    const raw_codewords = numRawDataModules(v) / 8;

    const num_short_blocks = blocks - raw_codewords % blocks;
    const short_block_data_len = raw_codewords / blocks - ecc_len;

    const divisor = try rsDivisor(gpa, ecc_len);
    defer gpa.free(divisor);

    const data_offsets = try gpa.alloc(usize, blocks);
    defer gpa.free(data_offsets);
    const data_lens = try gpa.alloc(usize, blocks);
    defer gpa.free(data_lens);
    const ecc_all = try gpa.alloc(u8, blocks * ecc_len);
    defer gpa.free(ecc_all);

    var offset: usize = 0;
    for (0..blocks) |b| {
        const len = short_block_data_len + @intFromBool(b >= num_short_blocks);
        data_offsets[b] = offset;
        data_lens[b] = len;
        offset += len;
        rsRemainder(data[offset - len .. offset], divisor, ecc_all[b * ecc_len ..][0..ecc_len]);
    }

    const result = try gpa.alloc(u8, raw_codewords);
    errdefer gpa.free(result);

    var out: usize = 0;
    const max_data_len = short_block_data_len + @intFromBool(num_short_blocks < blocks);
    for (0..max_data_len) |i| {
        for (0..blocks) |b| {
            if (i < data_lens[b]) {
                result[out] = data[data_offsets[b] + i];
                out += 1;
            }
        }
    }
    for (0..ecc_len) |i| {
        for (0..blocks) |b| {
            result[out] = ecc_all[b * ecc_len + i];
            out += 1;
        }
    }
    std.debug.assert(out == raw_codewords);

    return result;
}

fn rsDivisor(gpa: Allocator, degree: usize) ![]u8 {
    const result = try gpa.alloc(u8, degree);
    errdefer gpa.free(result);
    @memset(result, 0);
    result[degree - 1] = 1;

    var root: u8 = 1;
    for (0..degree) |_| {
        for (0..degree) |j| {
            result[j] = gfMul(result[j], root);
            if (j + 1 < degree) result[j] ^= result[j + 1];
        }
        root = gfMul(root, 0x02);
    }
    return result;
}

fn rsRemainder(data: []const u8, divisor: []const u8, result: []u8) void {
    @memset(result, 0);
    for (data) |b| {
        const factor = b ^ result[0];
        std.mem.copyForwards(u8, result[0 .. result.len - 1], result[1..]);
        result[result.len - 1] = 0;
        for (divisor, 0..) |d, i| {
            result[i] ^= gfMul(d, factor);
        }
    }
}

fn gfMul(x: u8, y: u8) u8 {
    var z: u32 = 0;
    var i: i32 = 7;
    while (i >= 0) : (i -= 1) {
        z = (z << 1) ^ ((z >> 7) * 0x11D);
        z ^= (@as(u32, (y >> @intCast(i)) & 1)) * x;
    }
    return @truncate(z);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "decode generated matrix back to input text" {
    const gpa = std.testing.allocator;
    const long_input: [200]u8 = @splat('x');
    const inputs = [_][]const u8{
        "hi",
        "http://192.168.1.100:8080/",
        "Hello, QR! https://example.com/abc?x=1&y=2",
        &long_input,
    };

    for (inputs) |input| {
        var code = try encode(gpa, input);
        defer code.deinit(gpa);

        const mask = try checkFormatBits(&code);
        code.applyMask(mask);

        // Read all non-function modules in the standard zigzag order.
        var bits: std.ArrayList(u8) = .empty;
        defer bits.deinit(gpa);
        var right: i32 = @as(i32, @intCast(code.size)) - 1;
        while (right >= 1) : (right -= 2) {
            if (right == 6) right = 5;
            var vert: i32 = 0;
            while (vert < @as(i32, @intCast(code.size))) : (vert += 1) {
                var j: i32 = 0;
                while (j < 2) : (j += 1) {
                    const x: usize = @intCast(right - j);
                    const upward = ((right + 1) & 2) == 0;
                    const y: usize = @intCast(if (upward)
                        @as(i32, @intCast(code.size)) - 1 - vert
                    else
                        vert);
                    const idx = y * code.size + x;
                    if (!code.functions[idx]) {
                        try bits.append(gpa, @intFromBool(code.modules[idx]));
                    }
                }
            }
        }

        const raw_codewords = numRawDataModules(code.version) / 8;
        const codewords = try gpa.alloc(u8, raw_codewords);
        defer gpa.free(codewords);
        for (0..raw_codewords) |i| {
            var b: u8 = 0;
            for (0..8) |k| b = (b << 1) | bits.items[i * 8 + k];
            codewords[i] = b;
        }

        const data = try deinterleave(gpa, code.version, codewords);
        defer gpa.free(data);

        var bit_pos: usize = 0;
        try std.testing.expectEqual(@as(usize, 0b0100), readBits(data, &bit_pos, 4));
        const len = readBits(data, &bit_pos, char_count_bits(code.version));
        try std.testing.expectEqual(input.len, len);

        const decoded = try gpa.alloc(u8, len);
        defer gpa.free(decoded);
        for (0..len) |i| decoded[i] = @intCast(readBits(data, &bit_pos, 8));
        try std.testing.expectEqualStrings(input, decoded);
    }
}

/// Reads the format info from the first copy, validates its BCH checksum, and
/// returns the mask that was used.
fn checkFormatBits(code: *const QrCode) !u3 {
    var raw: u32 = 0;
    for (0..6) |i| raw |= @as(u32, @intFromBool(code.modules[i * code.size + 8])) << @intCast(i);
    raw |= @as(u32, @intFromBool(code.modules[7 * code.size + 8])) << 6;
    raw |= @as(u32, @intFromBool(code.modules[8 * code.size + 8])) << 7;
    raw |= @as(u32, @intFromBool(code.modules[8 * code.size + 7])) << 8;
    for (9..15) |i| raw |= @as(u32, @intFromBool(code.modules[8 * code.size + (14 - i)])) << @intCast(i);

    const bits = raw ^ 0x5412;
    const data: u32 = bits >> 10;
    const ecl: u32 = data >> 3;
    const mask: u3 = @intCast(data & 7);
    try std.testing.expectEqual(ecc_format_bits_m, ecl);

    // Recompute the BCH remainder and compare.
    var rem: u32 = data;
    for (0..10) |_| rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    try std.testing.expectEqual(data << 10 | rem, bits);

    return mask;
}

fn deinterleave(gpa: Allocator, version: u8, codewords: []const u8) ![]u8 {
    const v: usize = version;
    const blocks: usize = num_blocks_per_version[v];
    const ecc_len: usize = ecc_codewords_per_block[v];
    const raw_codewords = numRawDataModules(v) / 8;
    const num_short_blocks = blocks - raw_codewords % blocks;
    const short_data = raw_codewords / blocks - ecc_len;

    const total_data = numDataCodewords(v);
    const data = try gpa.alloc(u8, total_data);
    errdefer gpa.free(data);

    const data_lens = try gpa.alloc(usize, blocks);
    defer gpa.free(data_lens);
    const data_offsets = try gpa.alloc(usize, blocks);
    defer gpa.free(data_offsets);

    var offset: usize = 0;
    for (0..blocks) |b| {
        const len = short_data + @intFromBool(b >= num_short_blocks);
        data_offsets[b] = offset;
        data_lens[b] = len;
        offset += len;
    }
    std.debug.assert(offset == total_data);

    var pos: usize = 0;
    const max_data_len = short_data + @intFromBool(num_short_blocks < blocks);
    for (0..max_data_len) |i| {
        for (0..blocks) |b| {
            if (i < data_lens[b]) {
                data[data_offsets[b] + i] = codewords[pos];
                pos += 1;
            }
        }
    }
    return data;
}

test "reed-solomon ECC matches reference implementation" {
    const gpa = std.testing.allocator;
    const data = [_]u8{
        0x40, 0x26, 0x86, 0x90, 0xEC, 0x11, 0xEC, 0x11,
        0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11,
    };
    const divisor = try rsDivisor(gpa, 10);
    defer gpa.free(divisor);

    var ecc: [10]u8 = undefined;
    rsRemainder(&data, divisor, &ecc);
    try std.testing.expectEqualSlices(
        u8,
        &.{ 0x11, 0xA0, 0x4D, 0xC1, 0x79, 0x9B, 0x05, 0x85, 0xF5, 0xDA },
        &ecc,
    );
}

test "matrix matches reference implementation" {
    const expected =
        \\#######....##.#######
        \\#.....#.####..#.....#
        \\#.###.#...###.#.###.#
        \\#.###.#..#.#..#.###.#
        \\#.###.#.#####.#.###.#
        \\#.....#..#.#..#.....#
        \\#######.#.#.#.#######
        \\..........#..........
        \\#.#.#.#..##.#...#..#.
        \\#.##......##.#.#.####
        \\....#.###.##.###.####
        \\..#.##.#.#.###.###.#.
        \\##.#..#.####.###..#..
        \\........#.....#...###
        \\#######..#..#...#..##
        \\#.....#..##...#...###
        \\#.###.#.###.#.#.#.#.#
        \\#.###.#..###.#.#.#.#.
        \\#.###.#.####.###.##.#
        \\#.....#..#####.###.#.
        \\#######.##.#.###.####
    ;

    const gpa = std.testing.allocator;
    var code = try encodeWithMask(gpa, "hi", 0);
    defer code.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 21), code.size);

    var y: usize = 0;
    var lines = std.mem.splitScalar(u8, expected, '\n');
    while (lines.next()) |line| : (y += 1) {
        try std.testing.expectEqual(code.size, line.len);
        for (0..code.size) |x| {
            try std.testing.expectEqual(line[x] == '#', code.modules[y * code.size + x]);
        }
    }
    try std.testing.expectEqual(@as(usize, 21), y);
}

fn readBits(data: []const u8, bit_pos: *usize, count: usize) usize {
    var value: usize = 0;
    for (0..count) |_| {
        const byte = data[bit_pos.* / 8];
        const shift: u3 = @intCast(7 - (bit_pos.* % 8));
        value = (value << 1) | ((byte >> shift) & 1);
        bit_pos.* += 1;
    }
    return value;
}
