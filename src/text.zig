const std = @import("std");
const c = @import("c_imports.zig");
const pixman = c.pixman;
const fcft = c.fcft;

pub const Font = struct {
    fcft_font: *fcft.struct_fcft_font,

    pub fn init() !Font {
        if (!fcft.fcft_init(0, false, 1)) {
            return error.FcftInitFailed;
        }

        const font_name: [*c]const u8 = "monospace:size=14";
        var name_ptrs = [_][*c]const u8{font_name};

        const font = fcft.fcft_from_name(1, &name_ptrs, null) orelse return error.FontLoadFailed;

        return .{ .fcft_font = font };
    }

    pub fn deinit(self: *Font) void {
        fcft.fcft_destroy(self.fcft_font);
        fcft.fcft_fini();
    }

    pub fn textWidth(self: *const Font, text: []const u8) i32 {
        var width: i32 = 0;
        var prev_cp: ?u21 = null;

        var i: usize = 0;
        while (i < text.len) {
            const cp_len = std.unicode.utf8ByteSequenceLength(text[i]) catch break;
            if (i + cp_len > text.len) break;
            const cp = std.unicode.utf8Decode(text[i .. i + cp_len]) catch break;
            i += cp_len;

            if (fcft.fcft_rasterize_char_utf32(self.fcft_font, @intCast(cp), 0)) |glyph| {
                if (prev_cp) |prev| {
                    var kern: c_long = 0;
                    _ = fcft.fcft_kerning(self.fcft_font, @intCast(prev), @intCast(cp), &kern, null);
                    width += @intCast(kern);
                }
                width += @intCast(glyph.*.advance.x);
                prev_cp = cp;
            }
        }

        return width;
    }

    pub fn renderText(
        self: *const Font,
        text: []const u8,
        dest_image: ?*pixman.pixman_image_t,
        x: *i32,
        y: i32,
        color: pixman.pixman_color_t,
    ) void {
        var prev_cp: ?u21 = null;

        var i: usize = 0;
        while (i < text.len) {
            const cp_len = std.unicode.utf8ByteSequenceLength(text[i]) catch break;
            if (i + cp_len > text.len) break;
            const cp = std.unicode.utf8Decode(text[i .. i + cp_len]) catch break;
            i += cp_len;

            if (fcft.fcft_rasterize_char_utf32(self.fcft_font, @intCast(cp), 0)) |glyph| {
                if (prev_cp) |prev| {
                    var kern: c_long = 0;
                    _ = fcft.fcft_kerning(self.fcft_font, @intCast(prev), @intCast(cp), &kern, null);
                    x.* += @intCast(kern);
                }

                var mutable_color = color;
                const color_img = pixman.pixman_image_create_solid_fill(@ptrCast(&mutable_color)) orelse continue;
                defer _ = pixman.pixman_image_unref(color_img);

                pixman.pixman_image_composite32(
                    3, // PIXMAN_OP_OVER
                    color_img,
                    @ptrCast(glyph.*.pix),
                    dest_image,
                    0,
                    0,
                    0,
                    0,
                    x.* + @as(i32, @intCast(glyph.*.x)),
                    y + @as(i32, @intCast(self.fcft_font.*.ascent)) - @as(i32, @intCast(glyph.*.y)),
                    @intCast(glyph.*.width),
                    @intCast(glyph.*.height),
                );

                x.* += @intCast(glyph.*.advance.x);
                prev_cp = cp;
            }
        }
    }

    pub fn height(self: *const Font) i32 {
        return self.fcft_font.*.height;
    }

    pub fn ascent(self: *const Font) i32 {
        return self.fcft_font.*.ascent;
    }
};
