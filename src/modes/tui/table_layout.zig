//! Shared markdown table detection, layout computation, and rendering.
const std = @import("std");
const frame = @import("frame.zig");
const theme = @import("theme.zig");

pub const max_cols: usize = 32;

pub const Layout = struct {
    ncols: usize,
    widths: [max_cols]usize,

    /// Fit padded columns without squeezing a multi-column glyph into one cell.
    /// If even the minimum widths do not fit, the caller stacks the cells.
    pub fn fit(self: *Layout, max_w: usize) bool {
        const overhead = 1 + 3 * self.ncols;
        const widths = self.widths[0..self.ncols];
        var total: usize = overhead;
        var minimum: usize = overhead;
        for (widths) |*w| {
            // No column can use more than the entire viewport.
            w.* = @max(@min(w.*, max_w), 1);
            total += w.*;
            minimum += @min(w.*, 2);
        }
        if (minimum > max_w) return false;
        while (total > max_w) {
            var widest: usize = 0;
            for (widths, 0..) |w, i| {
                if (w > widths[widest]) widest = i;
            }
            widths[widest] -= 1;
            total -= 1;
        }
        return true;
    }
};

pub const Rule = enum {
    top,
    mid,
    bottom,
};

// -- Detection --

fn trimLeft(line: []const u8) []const u8 {
    var start: usize = 0;
    while (start < line.len and (line[start] == ' ' or line[start] == '\t')) : (start += 1) {}
    return line[start..];
}

pub fn isTableLine(line: []const u8) bool {
    const t = trimLeft(line);
    return t.len > 0 and t[0] == '|';
}

pub fn isSepLine(line: []const u8) bool {
    const t = trimLeft(line);
    if (t.len < 3 or t[0] != '|') return false;
    for (t) |c| {
        switch (c) {
            '|', '-', ':', ' ', '\t' => {},
            else => return false,
        }
    }
    return std.mem.indexOfScalar(u8, t, '-') != null;
}

// -- Cell splitting --

pub fn splitCells(line: []const u8, buf: *[max_cols][]const u8) usize {
    const t = trimLeft(line);
    var rest = t;
    if (rest.len > 0 and rest[0] == '|') rest = rest[1..];
    if (rest.len > 0 and rest[rest.len - 1] == '|') rest = rest[0 .. rest.len - 1];

    var n: usize = 0;
    while (rest.len > 0 and n < buf.len) {
        if (std.mem.indexOfScalar(u8, rest, '|')) |pipe| {
            buf[n] = std.mem.trim(u8, rest[0..pipe], " \t");
            n += 1;
            rest = rest[pipe + 1 ..];
        } else {
            buf[n] = std.mem.trim(u8, rest, " \t");
            n += 1;
            break;
        }
    }
    return n;
}

// -- Rendering --

pub fn renderRule(
    frm: *frame.Frame,
    x: usize,
    y: usize,
    max_w: usize,
    layout: Layout,
    base_st: frame.Style,
    rule: Rule,
) frame.Frame.PosError!void {
    if (max_w == 0 or layout.ncols == 0) return;

    const border_st = frame.Style{
        .fg = theme.get().border_muted,
        .bg = base_st.bg,
    };

    const left_cp: u21 = switch (rule) {
        .top => 0x250C, // ┌
        .mid => 0x251C, // ├
        .bottom => 0x2514, // └
    };
    const mid_cp: u21 = switch (rule) {
        .top => 0x252C, // ┬
        .mid => 0x253C, // ┼
        .bottom => 0x2534, // ┴
    };
    const right_cp: u21 = switch (rule) {
        .top => 0x2510, // ┐
        .mid => 0x2524, // ┤
        .bottom => 0x2518, // ┘
    };

    var col: usize = 0;
    if (col < max_w) {
        try frm.set(x + col, y, left_cp, border_st);
        col += 1;
    }

    var ci: usize = 0;
    while (ci < layout.ncols) : (ci += 1) {
        const seg_w = layout.widths[ci] + 2;
        var k: usize = 0;
        while (k < seg_w and col < max_w) : (k += 1) {
            try frm.set(x + col, y, 0x2500, border_st);
            col += 1;
        }
        if (col < max_w) {
            const cp = if (ci + 1 < layout.ncols) mid_cp else right_cp;
            try frm.set(x + col, y, cp, border_st);
            col += 1;
        }
    }
}

pub fn renderRow(
    frm: *frame.Frame,
    x: usize,
    y: usize,
    cells: []const []const frame.Cell,
    layout: Layout,
    base_st: frame.Style,
) frame.Frame.PosError!void {
    const border_st = frame.Style{ .fg = theme.get().border_muted, .bg = base_st.bg };
    var col = x;
    try frm.set(col, y, 0x2502, border_st);
    col += 1;
    for (cells, layout.widths[0..layout.ncols]) |cell, width| {
        try frm.set(col, y, ' ', base_st);
        col += 1;
        for (cell) |glyph| {
            try frm.setCell(col, y, glyph);
            col += 1;
        }
        for (cell.len..width + 1) |_| {
            try frm.set(col, y, ' ', base_st);
            col += 1;
        }
        try frm.set(col, y, 0x2502, border_st);
        col += 1;
    }
}

// ============================================================
// Tests
// ============================================================

const testing = std.testing;

test "isTableLine detects pipe-prefixed lines" {
    try testing.expect(isTableLine("| foo |"));
    try testing.expect(isTableLine("  | bar |"));
    try testing.expect(!isTableLine("no pipe"));
    try testing.expect(!isTableLine(""));
}

test "isSepLine detects separator lines" {
    try testing.expect(isSepLine("|---|---|"));
    try testing.expect(isSepLine("| --- | :---: |"));
    try testing.expect(isSepLine("|:---|---:|"));
    try testing.expect(!isSepLine("| data | here |"));
    try testing.expect(!isSepLine("---"));
}

test "splitCells parses pipe-delimited cells" {
    var buf: [max_cols][]const u8 = undefined;
    const n = splitCells("| hello | world | 42 |", &buf);
    try testing.expectEqual(@as(usize, 3), n);
    try testing.expectEqualStrings("hello", buf[0]);
    try testing.expectEqualStrings("world", buf[1]);
    try testing.expectEqualStrings("42", buf[2]);
}

test "splitCells handles no trailing pipe" {
    var buf: [max_cols][]const u8 = undefined;
    const n = splitCells("| a | b", &buf);
    try testing.expectEqual(@as(usize, 2), n);
    try testing.expectEqualStrings("a", buf[0]);
    try testing.expectEqualStrings("b", buf[1]);
}

test "table layout shrinks wide columns or falls back when they cannot fit" {
    var layout = Layout{ .ncols = 2, .widths = @splat(0) };
    layout.widths[0] = 12;
    layout.widths[1] = 1;
    try testing.expect(layout.fit(13));
    try testing.expectEqualSlices(usize, &.{ 5, 1 }, layout.widths[0..2]);
    try testing.expect(!layout.fit(9));
}
