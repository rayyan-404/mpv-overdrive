local mp = require "mp"
local utils = require "mp.utils"
local mat_file = mp.command_native({ "expand-path", "~/.config/matugen/generated/mpv.json" })
local mat_mtime = 0
local MAT_DEF = { bg = "0B0B0B", bord = "D4D4D4", acc = "FFFFFF", txt = "FFFFFF" }
local mat_c = { bg = "0B0B0B", bord = "D4D4D4", acc = "FFFFFF", txt = "FFFFFF" }
local function hex_bgr(hx, fb)
    local h = tostring(hx or ""):gsub("^#", "")
    if #h ~= 6 or not h:match("^[0-9a-fA-F]+$") then return fb end
    return (h:sub(5,6) .. h:sub(3,4) .. h:sub(1,2)):upper()
end
local function sync_mat_hud(force)
    if not mp.get_property_bool("user-data/matugen-theme", false) then mat_c = MAT_DEF; return end
    local info = utils.file_info(mat_file)
    if not info then return end
    if not force and info.mtime == mat_mtime then return end
    local f = io.open(mat_file, "r")
    if not f then return end
    local d = utils.parse_json(f:read("*a") or "{}")
    f:close()
    if type(d) == "table" then
        mat_mtime = info.mtime or 0
        mat_c = {
            bg   = hex_bgr(d.background, "1E201F"),
            bord = hex_bgr(d.window_border, "414944"),
            acc  = hex_bgr(d.foreground, "A1D1BB"),
            txt  = hex_bgr(d.background_text, "E2E3E0"),
        }
    end
end


local HIDE_DELAY = 3
local HOVER_DURATION = 0.18
local FADE_DURATION = 0.250
local CLICK_DURATION = 0.22
local FRAME_INTERVAL = 1 / 120

local MARGIN_X = 24
local MARGIN_Y = 22
local PILL_GAP = 14
local PILL_HEIGHT = 38
local TEXT_FONT = "Inter"
local MAX_VOLUME = 150
local SPEED_PRESETS = { 0.5, 1.0, 1.25, 1.5, 2.0 }

local ui = mp.create_osd_overlay("ass-events")
ui.z = 10

local S = {
    ui_alpha = 0.0,
    target_alpha = 0.0,
    hide_timer = nil,
    hover_timer = nil,
    fade_timer = nil,
    click_timer = nil,
    vol_drag_timer = nil,
    hovered_zone = nil,
    click_bound = false,
    hp = { 0, 0, 0, 0, 0, 0, 0, 0, 0 },
    sp_hp = { 0, 0, 0, 0, 0 },
    ca = {},
    vol_expand = 1.0,
    is_dragging_vol = false,
    vol_hold_until = 0,
    speed_expand = 0.0,
    hovered_speed_idx = nil,
    clicked_speed_idx = nil,
    last_hover_tick = nil,
    last_fade_tick = nil,
}

local render, schedule_hide

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
local function lerp(a, b, t) return a + (b - a) * t end
local function ease_out(t) local u = 1 - clamp(t, 0, 1); return 1 - u * u * u end
local function ease_in_out(t)
    t = clamp(t, 0, 1)
    if t < 0.5 then return 4 * t * t * t end
    local f = -2 * t + 2
    return 1 - (f * f * f) / 2
end
local function press_curve(t) return math.sin(math.pow(clamp(t, 0, 1), 0.75) * math.pi) end
local function get_scale(w, h) return clamp(math.min(w / 1280, h / 720), 0.70, 1.45) * 1.25 end

local function scale_ass_alpha(hex_alpha, mult)
    local base_a = tonumber(hex_alpha or "00", 16) or 0
    local opacity = (1.0 - base_a / 255.0) * ease_in_out(S.ui_alpha) * (mult or 1.0)
    return string.format("%02X", math.floor(255 * (1.0 - clamp(opacity, 0.0, 1.0)) + 0.5))
end

local function stadium_path(w, h)
    if w <= 0.1 or h <= 0.1 then return "" end
    local r = math.min(h * 0.5, w * 0.5)
    local k = 0.5522848 * r
    local x1 = r
    local x2 = math.max(r, w - r)
    return table.concat({
        string.format("m %.2f %.2f", x1, 0),
        string.format("l %.2f %.2f", x2, 0),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", x2 + k, 0, w, r - k, w, r),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", w, r + k, x2 + k, h, x2, h),
        string.format("l %.2f %.2f", x1, h),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", x1 - k, h, 0, r + k, 0, r),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f c", 0, r - k, x1 - k, 0, x1, 0),
    }, " ")
end

local function circle_path(r)
    local k = 0.5522848 * r
    return string.format(
        "m %.2f 0 b %.2f 0 %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f 0 %.2f 0 %.2f b 0 %.2f %.2f 0 %.2f 0 c",
        r, r + k, 2 * r, r - k, 2 * r, r,
        2 * r, r + k, r + k, 2 * r, r, 2 * r,
        r - k, 2 * r, r + k, r,
        r - k, r - k, r
    )
end

local function rounded_rect_cw(x1, y1, x2, y2, r)
    local k = 0.5522848 * r
    return table.concat({
        string.format("m %.2f %.2f", x1 + r, y1),
        string.format("l %.2f %.2f", x2 - r, y1),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", x2 - r + k, y1, x2, y1 + r - k, x2, y1 + r),
        string.format("l %.2f %.2f", x2, y2 - r),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", x2, y2 - r + k, x2 - r + k, y2, x2 - r, y2),
        string.format("l %.2f %.2f", x1 + r, y2),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", x1 + r - k, y2, x1, y2 - r + k, x1, y2 - r),
        string.format("l %.2f %.2f", x1, y1 + r),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f c", x1, y1 + r - k, x1 + r - k, y1, x1 + r, y1),
    }, " ")
end

local function rounded_rect_ccw(x1, y1, x2, y2, r)
    local k = 0.5522848 * r
    return table.concat({
        string.format("m %.2f %.2f", x1 + r, y1),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", x1 + r - k, y1, x1, y1 + r - k, x1, y1 + r),
        string.format("l %.2f %.2f", x1, y2 - r),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", x1, y2 - r + k, x1 + r - k, y2, x1 + r, y2),
        string.format("l %.2f %.2f", x2 - r, y2),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", x2 - r + k, y2, x2, y2 - r + k, x2, y2 - r),
        string.format("l %.2f %.2f", x2, y1 + r),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", x2, y1 + r - k, x2 - r + k, y1, x2 - r, y1),
        string.format("l %.2f %.2f c", x1 + r, y1),
    }, " ")
end

local function draw_pill_bg(x, y, w, h, hover_t, press_s)
    local t = ease_out(hover_t or 0)
    local s = lerp(1.0, 1.06, t) * (press_s or 1.0)
    local sw, sh = w * s, h * s
    local sx, sy = x + (w - sw) * 0.5, y + (h - sh) * 0.5
    local c_val = math.floor(lerp(11, 145, t))
    local fill_color = (t <= 0.02) and mat_c.bg or string.format("%02X%02X%02X", c_val, c_val, c_val)
    local fill_alpha = string.format("%02X", math.floor(lerp(0x72, 0x56, t)))
    local bord = math.max(1.1, sh * 0.032)
    local ring_alpha = string.format("%02X", math.floor(lerp(0xA8, 0x65, t)))
    return string.format(
        [[{\an7\pos(%.2f,%.2f)\p1\bord%.2f\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]],
        sx, sy, bord, mat_c.bord, scale_ass_alpha(ring_alpha), fill_color, scale_ass_alpha(fill_alpha), stadium_path(sw, sh)
    )
end

local function draw_fading_pill(x, y, w, h, opacity, press_s)
    if opacity <= 0.005 then return "" end
    local s = press_s or 1.0
    local sw, sh = w * s, h * s
    local sx, sy = x + (w - sw) * 0.5, y + (h - sh) * 0.5
    local bord = math.max(1.1, sh * 0.032)
    return string.format(
        [[{\an7\pos(%.2f,%.2f)\p1\bord%.2f\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]],
        sx, sy, bord, mat_c.bord, scale_ass_alpha("A8", opacity), mat_c.bg, scale_ass_alpha("72", opacity), stadium_path(sw, sh)
    )
end

local function draw_btn_hover(cx, cy, h, hover_t, press_s)
    local t = ease_out(hover_t or 0)
    if t <= 0.01 then return "" end
    local pad = math.max(3, h * 0.11)
    local d = (h - pad * 2) * lerp(0.82, 1.06, t) * (press_s or 1.0)
    local x, y = cx - d * 0.5, cy - d * 0.5
    local c_val = math.floor(lerp(24, 145, t))
    local fill_color = string.format("%02X%02X%02X", c_val, c_val, c_val)
    local bord = math.max(1.1, d * 0.032)
    local ring_alpha = math.floor(lerp(0xFF, 0x65, t))
    local alpha_val = math.floor(lerp(0xFF, 0x56, t))
    return string.format(
        [[{\an7\pos(%.2f,%.2f)\p1\bord%.2f\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]],
        x, y, bord, mat_c.bord, scale_ass_alpha(string.format("%02X", ring_alpha)), fill_color, scale_ass_alpha(string.format("%02X", alpha_val)), stadium_path(d, d)
    )
end

local function vec_icon(path_str, is_dim)
    return string.format(
        [[{\an7\pos(0,0)\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s{\p0}]],
        scale_ass_alpha(is_dim and "55" or "00"), path_str
    )
end

local function draw_sub_icon(cx, cy, s, is_dim)
    local hw, hh = 6.6 * s, 5.6 * s
    local t, cr = 1.45 * s, 2.2 * s
    local outer = rounded_rect_cw(cx - hw, cy - hh, cx + hw, cy + hh, cr)
    local inner = rounded_rect_ccw(cx - hw + t, cy - hh + t, cx + hw - t, cy + hh - t, math.max(0.6, cr - t * 0.7))
    local lh, lr = 0.65 * s, 0.5 * s
    local l1a = rounded_rect_cw(cx - 3.4 * s, cy + 0.3 * s - lh, cx - 1.1 * s, cy + 0.3 * s + lh, lr)
    local l1b = rounded_rect_cw(cx + 0.1 * s, cy + 0.3 * s - lh, cx + 3.4 * s, cy + 0.3 * s + lh, lr)
    local l2  = rounded_rect_cw(cx - 3.4 * s, cy + 2.5 * s - lh, cx + 2.2 * s, cy + 2.5 * s + lh, lr)
    return vec_icon(table.concat({ outer, inner, l1a, l1b, l2 }, " "), is_dim)
end

local function draw_audio_icon(cx, cy, s, is_dim)
    local r_out, thick = 6.2 * s, 1.55 * s
    local r_in = r_out - thick
    local k = 0.5522848
    local arch_y = cy - 0.3 * s
    local ko, ki = k * r_out, k * r_in
    local band = table.concat({
        string.format("m %.2f %.2f", cx - r_out, arch_y + 1.8 * s),
        string.format("l %.2f %.2f", cx - r_out, arch_y),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", cx - r_out, arch_y - ko, cx - ko, arch_y - r_out, cx, arch_y - r_out),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", cx + ko, arch_y - r_out, cx + r_out, arch_y - ko, cx + r_out, arch_y),
        string.format("l %.2f %.2f", cx + r_out, arch_y + 1.8 * s),
        string.format("l %.2f %.2f", cx + r_in, arch_y + 1.8 * s),
        string.format("l %.2f %.2f", cx + r_in, arch_y),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", cx + r_in, arch_y - ki, cx + ki, arch_y - r_in, cx, arch_y - r_in),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", cx - ki, arch_y - r_in, cx - r_in, arch_y - ki, cx - r_in, arch_y),
        string.format("l %.2f %.2f c", cx - r_in, arch_y + 1.8 * s),
    }, " ")
    local cup_w, cup_y1, cup_y2, cup_r = 2.3 * s, arch_y + 0.6 * s, arch_y + 5.6 * s, 1.1 * s
    local left_cup  = rounded_rect_cw(cx - r_out, cup_y1, cx - r_out + cup_w, cup_y2, cup_r)
    local right_cup = rounded_rect_cw(cx + r_out - cup_w, cup_y1, cx + r_out, cup_y2, cup_r)
    return vec_icon(band .. " " .. left_cup .. " " .. right_cup, is_dim)
end

local function draw_chapters_icon(cx, cy, s, is_dim)
    local hw, hh, st, cr = 6.6 * s, 5.2 * s, 1.45 * s, 1.6 * s
    local l_out = rounded_rect_cw(cx - hw, cy - hh, cx + st * 0.45, cy + hh, cr)
    local l_in  = rounded_rect_ccw(cx - hw + st, cy - hh + st, cx - st * 0.45, cy + hh - st, math.max(0.5, cr * 0.45))
    local r_out = rounded_rect_cw(cx - st * 0.45, cy - hh, cx + hw, cy + hh, cr)
    local r_in  = rounded_rect_ccw(cx + st * 0.45, cy - hh + st, cx + hw - st, cy + hh - st, math.max(0.5, cr * 0.45))
    local lh, lr = 0.55 * s, 0.45 * s
    local line1 = rounded_rect_cw(cx + 1.8 * s, cy - 1.5 * s - lh, cx + 4.4 * s, cy - 1.5 * s + lh, lr)
    local line2 = rounded_rect_cw(cx + 1.8 * s, cy + 1.5 * s - lh, cx + 4.4 * s, cy + 1.5 * s + lh, lr)
    return vec_icon(table.concat({ l_out, l_in, r_out, r_in, line1, line2 }, " "), is_dim)
end

local function draw_speaker_icon(cx, cy, s, is_muted, is_boost)
    local bx1, bx2 = cx - 6.2 * s, cx - 3.2 * s
    local by1, by2 = cy - 2.4 * s, cy + 2.4 * s
    local cx_tip = cx + 0.4 * s
    local cy_top, cy_bot = cy - 5.2 * s, cy + 5.2 * s
    local st = 1.4 * s
local body_out = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f c", bx1, by1, bx2, by1, cx_tip, cy_top, cx_tip, cy_bot, bx2, by2, bx1, by2)
local body_in  = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f c", bx1 + st, by1 + st, bx1 + st, by2 - st, bx2 + st * 0.4, by2 - st, cx_tip - st, cy_bot - st * 1.6, cx_tip - st, cy_top + st * 1.6, bx2 + st * 0.4, by1 + st)
if is_muted then
local mx, d, t = cx + 4.2 * s, 2.4 * s, 0.85 * s
local x1 = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", mx - d + t, cy - d - t, mx + d + t, cy + d - t, mx + d - t, cy + d + t, mx - d - t, cy - d + t)
local x2 = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", mx + d + t, cy - d + t, mx - d + t, cy + d + t, mx - d - t, cy + d - t, mx + d - t, cy - d - t)
return vec_icon(table.concat({ body_out, body_in, x1, x2 }, " "), true)
else
local w1_x, w1_h, w2_x, w2_h, wt = cx + 2.5 * s, 2.6 * s, cx + 4.7 * s, 4.6 * s, 1.25 * s
local wave1 = string.format("m %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f c", w1_x, cy - w1_h, w1_x + 1.6 * s, cy - w1_h * 0.5, w1_x + 1.6 * s, cy + w1_h * 0.5, w1_x, cy + w1_h, w1_x + wt, cy + w1_h, w1_x + wt + 1.6 * s, cy + w1_h * 0.5, w1_x + wt + 1.6 * s, cy - w1_h * 0.5, w1_x + wt, cy - w1_h)
local wave2 = string.format("m %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f c", w2_x, cy - w2_h, w2_x + 2.4 * s, cy - w2_h * 0.5, w2_x + 2.4 * s, cy + w2_h * 0.5, w2_x, cy + w2_h, w2_x + wt, cy + w2_h, w2_x + wt + 2.4 * s, cy + w2_h * 0.5, w2_x + wt + 2.4 * s, cy - w2_h * 0.5, w2_x + wt, cy - w2_h)
return vec_icon(table.concat({ body_out, body_in, wave1, wave2 }, " "), false):gsub("FFFFFF", "FFFFFF"):gsub("FFFFFF", "FFFFFF")
end
end
local function draw_playlist_icon(cx, cy, s)
local lx1, lh, lr = cx - 6.2 * s, 0.72 * s, 0.6 * s
local bar1 = rounded_rect_cw(lx1, cy - 3.6 * s - lh, cx + 5.8 * s, cy - 3.6 * s + lh, lr)
local bar2 = rounded_rect_cw(lx1, cy - 0.2 * s - lh, cx + 5.8 * s, cy - 0.2 * s + lh, lr)
local bar3 = rounded_rect_cw(lx1, cy + 3.2 * s - lh, cx + 0.4 * s, cy + 3.2 * s + lh, lr)
local tx1, tx2, ty_mid, th, st = cx + 2.1 * s, cx + 6.2 * s, cy + 3.0 * s, 2.6 * s, 1.15 * s
local tri_out = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f c", tx1, ty_mid - th, tx2, ty_mid, tx1, ty_mid + th)
local tri_in  = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f c", tx1 + st * 0.85, ty_mid - th + st * 1.15, tx1 + st * 0.85, ty_mid + th - st * 1.15, tx2 - st * 1.25, ty_mid)
return vec_icon(table.concat({ bar1, bar2, bar3, tri_out, tri_in }, " "), false)
end
local function draw_bookmark_icon(cx, cy, s)
local w, h, st = 4.4 * s, 5.8 * s, 1.45 * s
local outer = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f c", cx - w, cy - h, cx + w, cy - h, cx + w, cy + h, cx, cy + 2.2 * s, cx - w, cy + h)
local inner = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f c", cx - w + st, cy - h + st, cx - w + st, cy + h - st * 1.6, cx, cy + 2.2 * s - st * 1.2, cx + w - st, cy + h - st * 1.6, cx + w - st, cy - h + st)
return vec_icon(outer .. " " .. inner, false)
end
local function draw_fullscreen_icon(cx, cy, s, is_fs)
local d, arm, st = 5.5 * s, 3.5 * s, 1.45 * s
local parts = {}
local corners = { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } }
for _, c in ipairs(corners) do
local sx, sy = c[1], c[2]
if is_fs then
local vx, vy = cx + sx * (d - arm), cy + sy * (d - arm)
local h_bar = rounded_rect_cw(math.min(vx - sx * st * 0.5, vx + sx * arm), vy - st * 0.5, math.max(vx - sx * st * 0.5, vx + sx * arm), vy + st * 0.5, 0.45 * s)
local v_bar = rounded_rect_cw(vx - st * 0.5, math.min(vy - sy * st * 0.5, vy + sy * arm), vx + st * 0.5, math.max(vy - sy * st * 0.5, vy + sy * arm), 0.45 * s)
parts[#parts + 1] = h_bar .. " " .. v_bar
else
local ox, oy = cx + sx * d, cy + sy * d
local h_bar = rounded_rect_cw(math.min(ox, ox - sx * arm), math.min(oy, oy - sy * st), math.max(ox, ox - sx * arm), math.max(oy, oy - sy * st), 0.45 * s)
local v_bar = rounded_rect_cw(math.min(ox, ox - sx * st), math.min(oy, oy - sy * arm), math.max(ox, ox - sx * st), math.max(oy, oy - sy * arm), 0.45 * s)
parts[#parts + 1] = h_bar .. " " .. v_bar
end
end
return vec_icon(table.concat(parts, " "), false)
end
local function format_speed(spd)
local s = string.format("%.2f", spd):gsub("0+$", ""):gsub("%.$", "")
return s .. "x"
end
local function draw_speed_text(cx, cy, text, font_size, alpha_hex, press_s, mult)
local sc = (press_s or 1.0) * 100
return string.format(
[[{\an5\pos(%.2f,%.2f)\fn%s\fs%d\fscx%.1f\fscy%.1f\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
cx, cy, TEXT_FONT, font_size, sc, sc, scale_ass_alpha(alpha_hex, mult), text
)
end
local function compute_layout(w, h, scale)
local margin_x = MARGIN_X * scale
local ph = PILL_HEIGHT * scale
local y0 = h - (MARGIN_Y * scale) - ph
local pad, btn_slot, gap = 4 * scale, 34 * scale, PILL_GAP * scale
local mute_d = ph
local mute_x = margin_x
local vol_exp_t = 1.0
local vol_expanded_w = 172 * scale
local vol_w = vol_expanded_w
local vol_track_x = mute_x + mute_d + 8 * scale
local vol_track_w = 108 * scale
local vol_pct_cx = 0
local shift_x = vol_w - mute_d
local x0 = mute_x + mute_d + gap + shift_x
local w1 = btn_slot * 3 + pad * 2
local sp_x = x0 + w1 + gap
local collapsed_w, item_w = 54 * scale, 44 * scale
local expanded_w = item_w * #SPEED_PRESETS + pad * 2
local exp_t = ease_in_out(S.speed_expand)
local sp_w = expanded_w
local fs_d = ph
local fs_x = w - margin_x - fs_d
local pl_w = 112 * scale
local pl_x = fs_x - gap - pl_w
local bm_d = ph
local bm_x = pl_x - gap - bm_d
return {
x0 = x0, y0 = y0, w = w1, h = ph, btn_slot = btn_slot, pad = pad,
z1_cx = x0 + pad + btn_slot * 0.5, z2_cx = x0 + pad + btn_slot * 1.5, z3_cx = x0 + pad + btn_slot * 2.5,
sp_x = sp_x, sp_w = sp_w, collapsed_w = collapsed_w, expanded_w = expanded_w, item_w = item_w, exp_t = exp_t,
mute_x = mute_x, mute_d = mute_d, vol_w = vol_w, vol_expanded_w = vol_expanded_w, vol_exp_t = vol_exp_t,
vol_track_x = vol_track_x, vol_track_w = vol_track_w, vol_pct_cx = vol_pct_cx,
bm_x = bm_x, bm_d = bm_d, pl_x = pl_x, pl_w = pl_w, fs_x = fs_x, fs_d = fs_d,
}
end
local function stop_hover_animation()
if S.hover_timer then S.hover_timer:kill(); S.hover_timer = nil end
S.last_hover_tick = nil
end
local function stop_click_animation()
if S.click_timer then S.click_timer:kill(); S.click_timer = nil end
S.ca = {}
S.clicked_speed_idx = nil
end
local function trigger_click_anim(zone)
S.ca[zone] = mp.get_time()
if S.click_timer then return end
S.click_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
local t, active = mp.get_time(), false
for z = 1, 9 do
if S.ca[z] then
if t - S.ca[z] >= CLICK_DURATION then S.ca[z] = nil else active = true end
end
end
if not active then stop_click_animation() end
render()
end)
end
local function ensure_hover_animation()
if S.hover_timer then return end
S.last_hover_tick = mp.get_time()
S.hover_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
local now = mp.get_time()
local dt = now - (S.last_hover_tick or now)
S.last_hover_tick = now
local step = dt / HOVER_DURATION
local active = false
for idx = 1, 9 do
local tgt = (S.hovered_zone == idx) and 1 or 0
local cur = S.hp[idx]
if cur < tgt then S.hp[idx] = math.min(tgt, cur + step); active = true
elseif cur > tgt then S.hp[idx] = math.max(tgt, cur - step); active = true end
end
local exp_step = dt / 0.24
local exp_tgt = (S.hovered_zone == 4) and 1.0 or 0.0
if S.speed_expand < exp_tgt then S.speed_expand = math.min(exp_tgt, S.speed_expand + exp_step); active = true
elseif S.speed_expand > exp_tgt then S.speed_expand = math.max(exp_tgt, S.speed_expand - exp_step); active = true end
for idx = 1, #SPEED_PRESETS do
local stgt = (S.hovered_zone == 4 and S.hovered_speed_idx == idx) and 1 or 0
local scur = S.sp_hp[idx]
if scur < stgt then S.sp_hp[idx] = math.min(stgt, scur + step); active = true
elseif scur > stgt then S.sp_hp[idx] = math.max(stgt, scur - step); active = true end
end
local hold_active = (now < S.vol_hold_until)
local vol_tgt = 1.0
if S.vol_expand < vol_tgt then S.vol_expand = math.min(vol_tgt, S.vol_expand + exp_step); active = true
elseif S.vol_expand > vol_tgt then S.vol_expand = math.max(vol_tgt, S.vol_expand - exp_step); active = true
elseif hold_active then active = true end
if not active then stop_hover_animation() end
render()
end)
end
render = function()
if S.ui_alpha <= 0.001 then ui.data = ""; ui:update(); return end
local w, h = mp.get_osd_size()
if not w or not h or w <= 0 or h <= 0 then return end
local scale = get_scale(w, h)
local geo = compute_layout(w, h, scale)
local now = mp.get_time()
local ps = {}
for z = 1, 9 do
local ct = S.ca[z] and clamp((now - S.ca[z]) / CLICK_DURATION, 0, 1) or 0
local dip = (z == 4) and 0.14 or ((z == 6) and 0.075 or 0.09)
ps[z] = 1.0 - dip * press_curve(ct)
end
local cy = geo.y0 + geo.h * 0.5
local sub_id = mp.get_property("sid", "no")
local sub_vis = mp.get_property_bool("sub-visibility", true)
local sub_dim = (sub_id == "no" or sub_id == false or not sub_vis)
local is_fs = mp.get_property_bool("fullscreen", false)
local raw_vol = clamp(mp.get_property_number("volume", 100) or 100, 0, MAX_VOLUME)
local is_muted = mp.get_property_bool("mute", false) or (raw_vol <= 0)
local eff_vol = is_muted and 0 or raw_vol
local cur_speed = mp.get_property_number("speed", 1.0) or 1.0
local fs = math.floor(13.5 * scale + 0.5)
local function ih(z) return lerp(1.0, 1.12, ease_out(S.hp[z])) end
local sp_s = lerp(1.0, 1.045, ease_out(S.hp[4]))
local parts = {
draw_fading_pill(geo.mute_x, geo.y0, geo.vol_w, geo.h, geo.vol_exp_t, 1.0),
draw_btn_hover(geo.mute_x + geo.mute_d * 0.5, cy, geo.h, S.hp[5], ps[5]),
draw_speaker_icon(geo.mute_x + geo.mute_d * 0.5, cy, scale * ps[5] * ih(5), is_muted, eff_vol >= 100),
draw_pill_bg(geo.x0, geo.y0, geo.w, geo.h, 0, 1.0),
draw_btn_hover(geo.z1_cx, cy, geo.h, S.hp[1], ps[1]),
draw_btn_hover(geo.z2_cx, cy, geo.h, S.hp[2], ps[2]),
draw_btn_hover(geo.z3_cx, cy, geo.h, S.hp[3], ps[3]),
draw_sub_icon(geo.z1_cx, cy, scale * ps[1] * ih(1), sub_dim),
draw_audio_icon(geo.z2_cx, cy, scale * ps[2] * ih(2), false),
draw_chapters_icon(geo.z3_cx, cy, scale * ps[3] * ih(3), (mp.get_property_number("chapters", 0) or 0) <= 0),
draw_fading_pill(geo.sp_x, geo.y0, geo.collapsed_w, geo.h, 1.0 - geo.exp_t, sp_s),
draw_fading_pill(geo.sp_x, geo.y0, geo.expanded_w, geo.h, geo.exp_t, sp_s),
draw_pill_bg(geo.bm_x, geo.y0, geo.bm_d, geo.h, S.hp[9], ps[9]),
draw_bookmark_icon(geo.bm_x + geo.bm_d * 0.5, cy, scale * ps[9] * ih(9)),
draw_pill_bg(geo.pl_x, geo.y0, geo.pl_w, geo.h, S.hp[6], ps[6]),
draw_playlist_icon(geo.pl_x + 24 * scale, cy, scale * ps[6] * ih(6)),
draw_speed_text(geo.pl_x + 68 * scale, cy, "Playlist", math.floor(14 * scale + 0.5), "00", ps[6] * ih(6), 1.0),
draw_pill_bg(geo.fs_x, geo.y0, geo.fs_d, geo.h, S.hp[7], ps[7]),
draw_fullscreen_icon(geo.fs_x + geo.fs_d * 0.5, cy, scale * ps[7] * ih(7), is_fs),
}
if geo.vol_exp_t > 0.005 then
local vop = geo.vol_exp_t
local tr_h = 2.6 * scale
local tr_y = cy - tr_h * 0.5
local ratio = clamp(eff_vol / MAX_VOLUME, 0.0, 1.0)
local fill_w = geo.vol_track_w * ratio
local is_boost = (eff_vol > 100)
local active_col = mat_c.acc
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&H6A6A6A&\1a&H%s&}%s{\p0}]],
geo.vol_track_x, tr_y, scale_ass_alpha("68", vop), stadium_path(geo.vol_track_w, tr_h)
)
if fill_w > 0.5 then
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&H%s&\1a&H%s&}%s{\p0}]],
geo.vol_track_x, tr_y, active_col, scale_ass_alpha("00", vop), stadium_path(fill_w, tr_h)
)
end
local vh = ease_out(S.hp[8])
local thumb_r = (S.is_dragging_vol and 11.5 or lerp(9.6, 10.8, vh)) * scale
local v_sc = S.is_dragging_vol and 118 or lerp(100, 112, vh)
local tcx = geo.vol_track_x + fill_w
local ring_w = math.max(1.3, 1.55 * scale)
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord%.2f\shad0\3c&H%s&\3a&H%s&\1c&H0B0B0B&\1a&H%s&}%s{\p0}]],
tcx - thumb_r, cy - thumb_r, ring_w, active_col, scale_ass_alpha("00", vop), scale_ass_alpha("14", vop), circle_path(thumb_r)
)
local pct_str = tostring(math.floor(eff_vol + 0.5))
parts[#parts + 1] = string.format(
[[{\an5\pos(%.2f,%.2f)\fn%s\fs%d\fscx%.1f\fscy%.1f\b1\bord0\shad0\1c&H%s&\1a&H%s&}%s]],
tcx, cy, TEXT_FONT, math.floor(10.0 * scale + 0.5), v_sc, v_sc,
(is_boost and "0000FF" or "FFFFFF"), scale_ass_alpha("00", vop), pct_str
)
end
if geo.exp_t < 0.995 then
local c_alpha = string.format("%02X", math.floor(255 * geo.exp_t))
parts[#parts + 1] = draw_speed_text(geo.sp_x + geo.collapsed_w * 0.5, cy, format_speed(cur_speed), fs, c_alpha, sp_s, 1.0)
end
if geo.exp_t > 0.005 then
local e_op = geo.exp_t
for idx, spd in ipairs(SPEED_PRESETS) do
local ix = geo.sp_x + geo.pad + (idx - 0.5) * geo.item_w
local is_cur = math.abs(cur_speed - spd) < 0.01
local ht = ease_out(S.sp_hp[idx] or 0)
local is_clk = (S.ca[4] ~= nil and S.clicked_speed_idx == idx)
local base_s = is_clk and ps[4] or 1.0
local bg_s = base_s * lerp((is_cur or is_clk) and 1.0 or 0.86, 1.06, ht)
local txt_s = base_s * lerp(1.0, 1.10, ht)
if (ht > 0.01 or is_cur or is_clk) then
local bw = (geo.item_w - 4 * scale) * bg_s
local bh = (geo.h - geo.pad * 2) * bg_s
local c_val = math.floor(lerp((is_cur or is_clk) and 46 or 24, 145, ht))
local base_a = math.floor(lerp((is_cur or is_clk) and 0x68 or 0xFF, 0x56, ht))
local final_a = math.floor(lerp(255, base_a, e_op))
local bord = math.max(1.0, bh * 0.032)
local ring_a = math.floor(lerp(255, math.floor(lerp(255, 0x65, ht)), e_op))
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord%.2f\shad0\3c&H%s&\3a&H%s&\1c&H%02X%02X%02X&\1a&H%s&}%s{\p0}]],
ix - bw * 0.5, cy - bh * 0.5, bord, mat_c.bord, scale_ass_alpha(string.format("%02X", ring_a)), c_val, c_val, c_val,
scale_ass_alpha(string.format("%02X", final_a)), stadium_path(bw, bh)
)
end
local txt_op = is_cur and e_op or lerp(e_op * 0.68, e_op, ht)
local txt_a = string.format("%02X", math.floor(255 * (1.0 - txt_op)))
parts[#parts + 1] = draw_speed_text(ix, cy, format_speed(spd), math.floor(12.5 * scale + 0.5), txt_a, txt_s, 1.0)
end
end
ui.res_x, ui.res_y = w, h
ui.data = table.concat(parts, "\n")
ui:update()
end
local function set_vol_from_mouse(mx, geo)
local r = clamp((mx - geo.vol_track_x) / geo.vol_track_w, 0.0, 1.0)
local new_vol = math.floor(r * MAX_VOLUME + 0.5)
mp.set_property_number("volume", new_vol)
if new_vol > 0 and mp.get_property_bool("mute", false) then
mp.set_property_bool("mute", false)
end
end
local function stop_vol_drag()
if S.vol_drag_timer then S.vol_drag_timer:kill(); S.vol_drag_timer = nil end
if S.is_dragging_vol then
S.is_dragging_vol = false
pcall(function() mp.set_property_bool("window-dragging", S.hovered_zone == nil) end)
S.vol_hold_until = mp.get_time() + 1.2
ensure_hover_animation()
schedule_hide()
end
end
local handle_down
local function sync_click_binding(active)
if active and not S.click_bound then
mp.add_forced_key_binding("MBTN_LEFT", "bottom-bar-click", function(tbl)
local ev = type(tbl) == "table" and tbl.event or "press"
if ev == "down" or ev == "press" then handle_down(false)
elseif ev == "up" then stop_vol_drag() end
end, { complex = true })
mp.add_forced_key_binding("MBTN_RIGHT", "bottom-bar-rclick", function() handle_down(true) end)
mp.add_forced_key_binding("WHEEL_UP", "bottom-bar-wup", function()
if S.hovered_zone == 5 or S.hovered_zone == 8 then
local nv = math.min(MAX_VOLUME, (mp.get_property_number("volume", 100) or 100) + 5)
mp.set_property_number("volume", nv)
S.vol_hold_until = mp.get_time() + 1.2
ensure_hover_animation()
elseif S.hovered_zone == 4 then mp.commandv("add", "speed", "0.05") end
schedule_hide()
end)
mp.add_forced_key_binding("WHEEL_DOWN", "bottom-bar-wdown", function()
if S.hovered_zone == 5 or S.hovered_zone == 8 then
local nv = math.max(0, (mp.get_property_number("volume", 100) or 100) - 5)
mp.set_property_number("volume", nv)
S.vol_hold_until = mp.get_time() + 1.2
ensure_hover_animation()
elseif S.hovered_zone == 4 then mp.commandv("add", "speed", "-0.05") end
schedule_hide()
end)
mp.add_forced_key_binding("AXIS_UP", "bottom-bar-aup", function(ev)
if S.hovered_zone == 5 or S.hovered_zone == 8 then
local sc = (type(ev) == "table" and tonumber(ev.scale)) or 1.0
local nv = clamp((mp.get_property_number("volume", 100) or 100) + 6 * sc, 0, MAX_VOLUME)
mp.set_property_number("volume", nv)
S.vol_hold_until = mp.get_time() + 1.2
ensure_hover_animation()
elseif S.hovered_zone == 4 then mp.commandv("add", "speed", "0.05") end
schedule_hide()
end, { complex = true })
mp.add_forced_key_binding("AXIS_DOWN", "bottom-bar-adown", function(ev)
if S.hovered_zone == 5 or S.hovered_zone == 8 then
local sc = (type(ev) == "table" and tonumber(ev.scale)) or 1.0
local nv = clamp((mp.get_property_number("volume", 100) or 100) - 6 * sc, 0, MAX_VOLUME)
mp.set_property_number("volume", nv)
S.vol_hold_until = mp.get_time() + 1.2
ensure_hover_animation()
elseif S.hovered_zone == 4 then mp.commandv("add", "speed", "-0.05") end
schedule_hide()
end, { complex = true })
S.click_bound = true
elseif not active and S.click_bound and not S.is_dragging_vol then
mp.remove_key_binding("bottom-bar-click")
mp.remove_key_binding("bottom-bar-rclick")
mp.remove_key_binding("bottom-bar-wup")
mp.remove_key_binding("bottom-bar-wdown"); mp.remove_key_binding("bottom-bar-aup"); mp.remove_key_binding("bottom-bar-adown")
S.click_bound = false
end
end
local function stop_fade_animation()
if S.fade_timer then S.fade_timer:kill(); S.fade_timer = nil end
S.last_fade_tick = nil
end
local function ensure_fade_animation()
if S.fade_timer then return end
S.last_fade_tick = mp.get_time()
S.fade_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
local now = mp.get_time()
local dt = now - (S.last_fade_tick or now)
S.last_fade_tick = now
local step = dt / FADE_DURATION
if S.ui_alpha < S.target_alpha then S.ui_alpha = math.min(S.target_alpha, S.ui_alpha + step)
elseif S.ui_alpha > S.target_alpha then S.ui_alpha = math.max(S.target_alpha, S.ui_alpha - step) end
if S.ui_alpha <= 0.001 and S.target_alpha == 0.0 then
S.ui_alpha, S.hovered_zone = 0.0, nil
stop_vol_drag(); sync_click_binding(false)
S.hp = { 0, 0, 0, 0, 0, 0, 0, 0, 0 }
S.sp_hp = { 0, 0, 0, 0, 0 }
S.vol_expand = 1.0; S.speed_expand = 0.0; S.hovered_speed_idx = nil
stop_hover_animation(); stop_click_animation(); stop_fade_animation()
elseif math.abs(S.ui_alpha - S.target_alpha) <= 0.001 then
S.ui_alpha = S.target_alpha; stop_fade_animation()
end
render()
end)
end
local function hide_controls()
if S.is_dragging_vol then return end
S.target_alpha = 0.0
ensure_fade_animation()
end
schedule_hide = function()
if S.hide_timer then S.hide_timer:kill() end
S.hide_timer = mp.add_timeout(HIDE_DELAY, hide_controls)
end
local function show_controls()
if mp.get_property_bool("user-data/menu-open", false) then return end
S.target_alpha = 1.0
if S.ui_alpha ~= S.target_alpha then ensure_fade_animation() else render() end
schedule_hide()
end
local function hit_test(mx, my, w, h, scale)
local geo = compute_layout(w, h, scale)
local y_pad = (S.vol_expand > 0.05) and (12 * scale) or 0
if my < geo.y0 - y_pad or my > geo.y0 + geo.h + y_pad then return nil, nil end
if mx >= geo.mute_x and mx <= geo.mute_x + geo.vol_w then
if mx <= geo.mute_x + geo.mute_d then return 5, nil
else return 8, nil end
end
if mx >= geo.x0 and mx <= geo.x0 + geo.w then
if mx < geo.x0 + geo.w / 3 then return 1, nil
elseif mx < geo.x0 + geo.w * 2 / 3 then return 2, nil
else return 3, nil end
end
if mx >= geo.sp_x and mx <= geo.sp_x + geo.sp_w then
local rel_x = mx - (geo.sp_x + geo.pad)
local idx = clamp(math.floor(rel_x / geo.item_w) + 1, 1, #SPEED_PRESETS)
return 4, idx
end
if mx >= geo.bm_x and mx <= geo.bm_x + geo.bm_d then return 9, nil end
if mx >= geo.pl_x and mx <= geo.pl_x + geo.pl_w then return 6, nil end
if mx >= geo.fs_x and mx <= geo.fs_x + geo.fs_d then return 7, nil end
return nil, nil
end
local function on_mouse_move()
    if mp.get_property_bool("user-data/menu-open", false) then return end
    local mx, my = mp.get_mouse_pos()
    local w, h = mp.get_osd_size()
    if mx and my and w and h and w > 0 and h > 0 then
        local sc = get_scale(w, h)
        local found, sp_idx = hit_test(mx, my, w, h, sc)
        if S.is_dragging_vol then
            found = 8
            set_vol_from_mouse(mx, compute_layout(w, h, sc))
            render()
        end
        if found ~= S.hovered_zone or sp_idx ~= S.hovered_speed_idx then
            S.hovered_zone = found; S.hovered_speed_idx = sp_idx
            pcall(function() mp.set_property_bool("window-dragging", found == nil and not S.is_dragging_vol) end)
            sync_click_binding(found ~= nil or S.is_dragging_vol); ensure_hover_animation()
        end
    end
    show_controls()
end
handle_down = function(reverse)
if mp.get_property_bool("user-data/menu-open", false) then return end
local mx, my = mp.get_mouse_pos()
local w, h = mp.get_osd_size()
if not mx or not my or not w or not h or w <= 0 or h <= 0 then return end
if S.target_alpha <= 0.5 then show_controls(); return end
local scale = get_scale(w, h)
local geo = compute_layout(w, h, scale)
local zone, sp_idx = hit_test(mx, my, w, h, scale)
if not zone then schedule_hide(); return end
local dir = reverse and "down" or "up"
if zone == 1 then
    trigger_click_anim(1)
    if reverse then mp.commandv("cycle", "sub", "up") else mp.commandv("script-message", "toggle-more-menu", "sub_tracks") end
elseif zone == 2 then
    trigger_click_anim(2)
    if reverse then mp.commandv("cycle", "audio", "up") else mp.commandv("script-message", "toggle-more-menu", "aud_tracks") end
elseif zone == 3 then
    trigger_click_anim(3)
    if reverse then
        if (mp.get_property_number("chapters", 0) or 0) > 0 then mp.commandv("add", "chapter", "1") end
    else
        mp.commandv("script-message", "toggle-more-menu", "chapters")
    end
elseif zone == 4 then
S.clicked_speed_idx = reverse and 2 or sp_idx
trigger_click_anim(4)
local target_spd = reverse and 1.0 or (sp_idx and SPEED_PRESETS[sp_idx])
if target_spd then mp.add_timeout(0.03, function() mp.set_property_number("speed", target_spd) end) end
elseif zone == 5 then
trigger_click_anim(5)
S.vol_hold_until = mp.get_time() + 1.2
ensure_hover_animation()
mp.commandv("cycle", "mute")
elseif zone == 8 then
if reverse then
mp.set_property_number("volume", 100)
else
S.is_dragging_vol = true
S.vol_hold_until = mp.get_time() + 1.2
ensure_hover_animation()
set_vol_from_mouse(mx, geo)
if not S.vol_drag_timer then
S.vol_drag_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
if not S.is_dragging_vol then stop_vol_drag(); return end
local cmx, _ = mp.get_mouse_pos()
local cw, ch = mp.get_osd_size()
if cmx and cw and ch and cw > 0 and ch > 0 then
set_vol_from_mouse(cmx, compute_layout(cw, ch, get_scale(cw, ch)))
render()
end
schedule_hide()
end)
end
end
elseif zone == 6 then
    trigger_click_anim(6)
    if reverse then mp.commandv("playlist-next") else mp.commandv("script-message", "toggle-more-menu", "playlist") end
elseif zone == 7 then trigger_click_anim(7); mp.commandv("cycle", "fullscreen")
elseif zone == 9 then
    trigger_click_anim(9)
    mp.commandv("script-message", "toggle-more-menu", "bookmarks")
end
render(); schedule_hide()
end
mp.observe_property("sid", "string", render)
mp.observe_property("sub-visibility", "bool", render)
mp.observe_property("aid", "string", render)
mp.observe_property("chapters", "number", render)
mp.observe_property("speed", "number", render)
mp.observe_property("mute", "bool", render)
mp.observe_property("volume", "number", render)
mp.observe_property("fullscreen", "bool", render)
mp.observe_property("mouse-pos", "native", function(_, pos) if pos and pos.x and pos.y then on_mouse_move() end end)
mp.observe_property("user-data/matugen-theme", "bool", function() sync_mat_hud(true); render() end)
mp.add_periodic_timer(1.5, function() if mp.get_property_bool("user-data/matugen-theme", false) then local oa = mat_c.acc; sync_mat_hud(false); if mat_c.acc ~= oa then render() end end end)
mp.observe_property("user-data/menu-open", "bool", function(_, v)
if v then
S.hovered_zone = nil; stop_vol_drag(); sync_click_binding(false)
S.ui_alpha = 0.0; S.target_alpha = 0.0; stop_fade_animation(); render()
else
mp.add_timeout(0.01, show_controls)
end
end)
mp.observe_property("osd-dimensions", "native", render)
mp.register_event("file-loaded", show_controls)
mp.register_event("video-reconfig", render)
mp.set_property_number("volume-max", 150)
show_controls()