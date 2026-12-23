//! Theme values exchanged with the terminal engine.
//!
//! The engine owns the authoritative default colours and the answer to a
//! colour-scheme query. Drawing stays a client concern; a theme change only
//! changes what the engine reports, never the bytes already on screen.

const std = @import("std");

/// One sRGB colour. Values are not premultiplied and never contain alpha.
pub const Rgb = struct {
    r: u8,
    g: u8,
    b: u8,
};

/// Light or dark, matching the engine's GhosttyColorScheme values.
pub const Scheme = enum(u8) {
    light = 0,
    dark = 1,
};

/// A viewer-declared terminal theme. `palette[0..palette_len]` carries 16–256
/// palette entries; indices beyond `palette_len` keep the engine's conventional
/// values for the extended colour cube and grey ramp.
pub const Theme = struct {
    pub const min_palette_len: usize = 16;
    pub const max_palette_len: usize = 256;

    foreground: Rgb,
    background: Rgb,
    cursor: Rgb,
    palette: [max_palette_len]Rgb = @splat(.{ .r = 0, .g = 0, .b = 0 }),
    palette_len: u16 = min_palette_len,
    scheme: Scheme,

    pub fn initAnsi(
        foreground: Rgb,
        background: Rgb,
        cursor: Rgb,
        ansi: [min_palette_len]Rgb,
        scheme: Scheme,
    ) Theme {
        var palette: [max_palette_len]Rgb = @splat(.{ .r = 0, .g = 0, .b = 0 });
        @memcpy(palette[0..min_palette_len], &ansi);
        return .{
            .foreground = foreground,
            .background = background,
            .cursor = cursor,
            .palette = palette,
            .palette_len = min_palette_len,
            .scheme = scheme,
        };
    }

    pub fn paletteSlice(self: *const Theme) []const Rgb {
        const len: usize = @min(@as(usize, self.palette_len), max_palette_len);
        return self.palette[0..len];
    }
};

/// Bytes a host writes to the child when the scheme changes. Programs ask
/// for this notification with mode 2031; an empty buffer means the mode is
/// off and nothing may be sent.
pub const report_len = 9;

pub fn reportSequence(scheme: Scheme) [report_len]u8 {
    const digit: u8 = switch (scheme) {
        .light => '2',
        .dark => '1',
    };
    return .{ 0x1b, '[', '?', '9', '9', '7', ';', digit, 'n' };
}

test "report sequence matches the color scheme contract" {
    try std.testing.expectEqualStrings("\x1b[?997;1n", &reportSequence(.dark));
    try std.testing.expectEqualStrings("\x1b[?997;2n", &reportSequence(.light));
}

test "theme paletteSlice respects palette_len and clamps to 256" {
    var ansi: [Theme.min_palette_len]Rgb = undefined;
    for (&ansi, 0..) |*slot, i| slot.* = .{ .r = @intCast(i), .g = 1, .b = 2 };
    var t = Theme.initAnsi(.{ .r = 1, .g = 2, .b = 3 }, .{ .r = 4, .g = 5, .b = 6 }, .{ .r = 7, .g = 8, .b = 9 }, ansi, .dark);
    try std.testing.expectEqual(@as(usize, 16), t.paletteSlice().len);
    try std.testing.expectEqual(@as(u8, 15), t.paletteSlice()[15].r);
    try std.testing.expectEqual(@as(u8, 0), t.palette[16].r);

    t.palette_len = 256;
    try std.testing.expectEqual(@as(usize, 256), t.paletteSlice().len);

    t.palette_len = 300;
    try std.testing.expectEqual(@as(usize, 256), t.paletteSlice().len);
}
