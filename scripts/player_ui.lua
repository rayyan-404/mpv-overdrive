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


-- ==========================================
-- CONFIGURATION
-- ==========================================

local HIDE_DELAY = 3
local ANIMATION_DURATION = 0.22
local HOVER_DURATION = 0.18
local FADE_DURATION = 0.250
local CLICK_DURATION = 0.22
local FRAME_INTERVAL = 1 / 60

-- Button radii: previous -> rewind -> play/pause -> forward -> next
local BASE_RADII = { 28, 35, 64, 35, 28 }
local BUTTON_GAP = 36

local SEEK_BIG = 10
local SEEK_SMALL = 3

-- ==========================================
-- STATE
-- ==========================================

local ui = mp.create_osd_overlay("ass-events")

local ui_alpha = 0.0
local target_alpha = 0.0
local hide_timer = nil
local animation_timer = nil
local hover_timer = nil
local fade_timer = nil
local click_timer = nil

local hovered_index = nil
local hover_progress = { 0, 0, 0, 0, 0 }
local click_anims = {}

local last_hover_tick = nil
local last_fade_tick = nil

local last_pause = mp.get_property_bool("pause", false)
local transition = nil

local render

-- ==========================================
-- HELPERS
-- ==========================================

local function clamp(v, low, high)
    return math.max(low, math.min(high, v))
end

local function lerp(a, b, t)
    return a + (b - a) * t
end

-- Smooth cubic ease-out
local function ease_out(t)
    local u = 1 - clamp(t, 0, 1)
    return 1 - u * u * u
end

-- Smooth quintic ease-in-out for ultra-silky fades & morphs
local function ease_in_out(t)
    t = clamp(t, 0, 1)
    if t < 0.5 then
        return 4 * t * t * t
    else
        local f = -2 * t + 2
        return 1 - (f * f * f) / 2
    end
end

-- Smooth tactile press curve (quick dip, soft settle)
local function press_curve(t)
    t = clamp(t, 0, 1)
    return math.sin(math.pow(t, 0.75) * math.pi)
end

local function get_scale(w, h)
    return clamp(math.min(w / 1280, h / 720), 0.65, 1.5) * 1.25
end

local function scale_ass_alpha(hex_alpha)
    local base_a = tonumber(hex_alpha or "00", 16) or 0
    local opacity = (1.0 - base_a / 255.0) * ease_in_out(ui_alpha)
    local out_a = math.floor(255 * (1.0 - clamp(opacity, 0.0, 1.0)) + 0.5)
    return string.format("%02X", out_a)
end

local function compute_layout(cx, cy, scale)
    local gap = BUTTON_GAP * scale
    local r1 = BASE_RADII[1] * scale
    local r2 = BASE_RADII[2] * scale
    local r3 = BASE_RADII[3] * scale
    local r4 = BASE_RADII[4] * scale
    local r5 = BASE_RADII[5] * scale

    local p3 = cx
    local p2 = cx - (r3 + r2 + gap)
    local p4 = cx + (r3 + r4 + gap)
    local p1 = p2 - (r2 + r1 + gap)
    local p5 = p4 + (r4 + r5 + gap)

    return { p1, p2, p3, p4, p5 }, { r1, r2, r3, r4, r5 }
end

-- ==========================================
-- PURE VECTOR GEOMETRY ENGINE
-- ==========================================

local function vec_wrap(path_str, color, alpha)
    return string.format(
        [[{\an7\pos(0,0)\p1\bord0\shad0\1c&H%s&\1a&H%s&}%s{\p0}]],
        mat_c.acc or "FFFFFF",
        scale_ass_alpha(alpha or "00"),
        path_str
    )
end

-- Closed polygon with Bezier-rounded corners
local function rounded_poly_path(pts, cr)
    local n = #pts
    local parts = {}
    local k = 0.5522848

    for i = 1, n do
        local prev = pts[(i - 2) % n + 1]
        local curr = pts[i]
        local next_pt = pts[i % n + 1]

        local v1x, v1y = prev[1] - curr[1], prev[2] - curr[2]
        local v2x, v2y = next_pt[1] - curr[1], next_pt[2] - curr[2]
        local len1 = math.sqrt(v1x * v1x + v1y * v1y)
        local len2 = math.sqrt(v2x * v2x + v2y * v2y)

        local r = math.min(cr, len1 * 0.45, len2 * 0.45)
        if len1 > 0 and len2 > 0 and r > 0.05 then
            local p1x = curr[1] + (v1x / len1) * r
            local p1y = curr[2] + (v1y / len1) * r
            local p2x = curr[1] + (v2x / len2) * r
            local p2y = curr[2] + (v2y / len2) * r

            local c1x = p1x + (curr[1] - p1x) * k
            local c1y = p1y + (curr[2] - p1y) * k
            local c2x = p2x + (curr[1] - p2x) * k
            local c2y = p2y + (curr[2] - p2y) * k

            if i == 1 then
                parts[#parts + 1] = string.format("m %.2f %.2f", p1x, p1y)
            else
                parts[#parts + 1] = string.format("l %.2f %.2f", p1x, p1y)
            end
            parts[#parts + 1] = string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", c1x, c1y, c2x, c2y, p2x, p2y)
        else
            if i == 1 then
                parts[#parts + 1] = string.format("m %.2f %.2f", curr[1], curr[2])
            else
                parts[#parts + 1] = string.format("l %.2f %.2f", curr[1], curr[2])
            end
        end
    end
    parts[#parts + 1] = "c"
    return table.concat(parts, " ")
end

-- Thick circular stroke arc with rounded endcaps
local function rounded_arc_path(cx, cy, r_mid, thickness, a1, a2)
    local half_t = thickness * 0.5
    local r_out = r_mid + half_t
    local r_in = r_mid - half_t

    local span = a2 - a1
    local steps = math.max(12, math.ceil(math.abs(span) / (math.pi / 16)))
    local dt = span / steps
    local handle = (4 / 3) * math.tan(dt / 4)

    local parts = {}
    local sx = cx + r_out * math.cos(a1)
    local sy = cy + r_out * math.sin(a1)
    parts[#parts + 1] = string.format("m %.2f %.2f", sx, sy)

    for i = 0, steps - 1 do
        local t0 = a1 + i * dt
        local t1 = t0 + dt
        local x0, y0 = cx + r_out * math.cos(t0), cy + r_out * math.sin(t0)
        local x3, y3 = cx + r_out * math.cos(t1), cy + r_out * math.sin(t1)
        local x1 = x0 - handle * r_out * math.sin(t0)
        local y1 = y0 + handle * r_out * math.cos(t0)
        local x2 = x3 + handle * r_out * math.sin(t1)
        local y2 = y3 - handle * r_out * math.cos(t1)
        parts[#parts + 1] = string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", x1, y1, x2, y2, x3, y3)
    end

    local cap2_cx = cx + r_mid * math.cos(a2)
    local cap2_cy = cy + r_mid * math.sin(a2)
    local dir2 = (span >= 0) and 1 or -1
    local nx2, ny2 = -dir2 * math.sin(a2), dir2 * math.cos(a2)
    local rx2, ry2 = math.cos(a2), math.sin(a2)
    local k_cap = 0.5522848 * half_t

    local p2_mid_x = cap2_cx + nx2 * half_t
    local p2_mid_y = cap2_cy + ny2 * half_t
    local p2_in_x  = cx + r_in * math.cos(a2)
    local p2_in_y  = cy + r_in * math.sin(a2)

    parts[#parts + 1] = string.format(
        "b %.2f %.2f %.2f %.2f %.2f %.2f",
        (cx + r_out * math.cos(a2)) + nx2 * k_cap, (cy + r_out * math.sin(a2)) + ny2 * k_cap,
        p2_mid_x + rx2 * k_cap, p2_mid_y + ry2 * k_cap,
        p2_mid_x, p2_mid_y
    )
    parts[#parts + 1] = string.format(
        "b %.2f %.2f %.2f %.2f %.2f %.2f",
        p2_mid_x - rx2 * k_cap, p2_mid_y - ry2 * k_cap,
        p2_in_x + nx2 * k_cap, p2_in_y + ny2 * k_cap,
        p2_in_x, p2_in_y
    )

    for i = steps, 1, -1 do
        local t0 = a1 + i * dt
        local t1 = t0 - dt
        local x0, y0 = cx + r_in * math.cos(t0), cy + r_in * math.sin(t0)
        local x3, y3 = cx + r_in * math.cos(t1), cy + r_in * math.sin(t1)
        local x1 = x0 + handle * r_in * math.sin(t0)
        local y1 = y0 - handle * r_in * math.cos(t0)
        local x2 = x3 - handle * r_in * math.sin(t1)
        local y2 = y3 + handle * r_in * math.cos(t1)
        parts[#parts + 1] = string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", x1, y1, x2, y2, x3, y3)
    end

    local cap1_cx = cx + r_mid * math.cos(a1)
    local cap1_cy = cy + r_mid * math.sin(a1)
    local nx1, ny1 = dir2 * math.sin(a1), -dir2 * math.cos(a1)
    local rx1, ry1 = -math.cos(a1), -math.sin(a1)

    local p1_mid_x = cap1_cx + nx1 * half_t
    local p1_mid_y = cap1_cy + ny1 * half_t
    local p1_in_x  = cx + r_in * math.cos(a1)
    local p1_in_y  = cy + r_in * math.sin(a1)

    parts[#parts + 1] = string.format(
        "b %.2f %.2f %.2f %.2f %.2f %.2f",
        p1_in_x + nx1 * k_cap, p1_in_y + ny1 * k_cap,
        p1_mid_x + rx1 * k_cap, p1_mid_y + ry1 * k_cap,
        p1_mid_x, p1_mid_y
    )
    parts[#parts + 1] = string.format(
        "b %.2f %.2f %.2f %.2f %.2f %.2f",
        p1_mid_x - rx1 * k_cap, p1_mid_y - ry1 * k_cap,
        sx + nx1 * k_cap, sy + ny1 * k_cap,
        sx, sy
    )

    parts[#parts + 1] = "c"
    return table.concat(parts, " ")
end

-- Pure vector capsule/stadium ring (counter-clockwise cutout for "0")
local function stadium_ring_path(cx, cy, w, h, stroke)
    local hw, hh = w * 0.5, h * 0.5
    local r_out = hw
    local k = 0.5522848
    local straight = math.max(0, hh - r_out)

    -- Outer clockwise capsule
    local ko = k * r_out
    local outer = string.format(
        "m %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f c",
        cx, cy - hh,
        cx + ko, cy - hh, cx + r_out, cy - straight - ko, cx + r_out, cy - straight,
        cx + r_out, cy + straight,
        cx + r_out, cy + straight + ko, cx + ko, cy + hh, cx, cy + hh,
        cx - ko, cy + hh, cx - r_out, cy + straight + ko, cx - r_out, cy + straight,
        cx - r_out, cy - straight,
        cx - r_out, cy - straight - ko, cx - ko, cy - hh, cx, cy - hh
    )

    -- Inner counter-clockwise capsule hole
    local r_in = math.max(0.8, r_out - stroke)
    local hh_in = math.max(r_in, hh - stroke)
    local st_in = math.max(0, hh_in - r_in)
    local ki = k * r_in

    local inner = string.format(
        "m %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f c",
        cx, cy - hh_in,
        cx - ki, cy - hh_in, cx - r_in, cy - st_in - ki, cx - r_in, cy - st_in,
        cx - r_in, cy + st_in,
        cx - r_in, cy + st_in + ki, cx - ki, cy + hh_in, cx, cy + hh_in,
        cx + ki, cy + hh_in, cx + r_in, cy + st_in + ki, cx + r_in, cy + st_in,
        cx + r_in, cy - st_in,
cx + r_in, cy - st_in - ki, cx + ki, cy - hh_in, cx, cy - hh_in
)
return outer .. " " .. inner
end
-- ==========================================
-- PURE VECTOR ICONS (MATHEMATICALLY CENTERED)
-- ==========================================
-- 1. Play / Pause Morph
local function draw_play_pause(x, y, radius)
local p = last_pause and 1.0 or 0.0
if transition then
local elapsed = mp.get_time() - transition.start
local t = clamp(elapsed / ANIMATION_DURATION, 0, 1)
local eased = ease_in_out(t)
local from_p = transition.from and 1.0 or 0.0
local to_p = transition.to and 1.0 or 0.0
p = lerp(from_p, to_p, eased)
end
local cx = x + lerp(0, radius * 0.06, p)
local cy = y
local hh = radius * 0.62
local hw = radius * 0.52
local cr = radius * 0.14
local left_pts = {
{ cx + lerp(-hw, -hw * 0.88, p),        cy + lerp(-hh, -hh * 0.96, p) },
{ cx + lerp(-hw * 0.24, hw * 0.98, p),  cy + lerp(-hh, -hh * 0.02, p) },
{ cx + lerp(-hw * 0.24, hw * 0.98, p),  cy + lerp(hh,   hh * 0.06, p) },
{ cx + lerp(-hw, -hw * 0.88, p),        cy + lerp(hh,   hh * 0.08, p) },
}
local right_pts = {
{ cx + lerp(hw * 0.24, -hw * 0.88, p),  cy + lerp(-hh, -hh * 0.08, p) },
{ cx + lerp(hw,         hw * 0.98, p),  cy + lerp(-hh, -hh * 0.06, p) },
{ cx + lerp(hw,         hw * 0.98, p),  cy + lerp(hh,   hh * 0.02, p) },
{ cx + lerp(hw * 0.24, -hw * 0.88, p),  cy + lerp(hh,   hh * 0.96, p) },
}
local path
if p >= 0.995 then
    path = rounded_poly_path({
        { cx - hw * 0.88, cy - hh * 0.96 },
        { cx + hw * 0.98, cy },
        { cx - hw * 0.88, cy + hh * 0.96 },
    }, radius * 0.115)
else
    path = rounded_poly_path(left_pts, cr) .. " " .. rounded_poly_path(right_pts, cr)
end
return vec_wrap(path, "FFFFFF", "00")
end
-- 2. Previous / Next Skip Icon
local function draw_skip_icon(x, y, radius, is_next)
local dir = is_next and 1 or -1
local hh = radius * 0.34
local cr = radius * 0.075
local bar_x1 = dir * radius * 0.22
local bar_x2 = dir * radius * 0.35
if bar_x1 > bar_x2 then
bar_x1, bar_x2 = bar_x2, bar_x1
end
local bar_pts = {
{ x + bar_x1, y - hh },
{ x + bar_x2, y - hh },
{ x + bar_x2, y + hh },
{ x + bar_x1, y + hh },
}
local tri_pts = {
{ x - dir * radius * 0.34, y - hh },
{ x + dir * radius * 0.16, y },
{ x - dir * radius * 0.34, y + hh },
}
local path = rounded_poly_path(bar_pts, cr) .. " " .. rounded_poly_path(tri_pts, cr)
return vec_wrap(path, "FFFFFF", "00")
end
-- 3. 100% Pure Vector Rewind / Forward 10s Icon (Zero Font Glyphs)
local function draw_seek_icon(x, y, radius, is_forward, click_t)
local dir = is_forward and 1 or -1
local kick = press_curve(click_t or 0) * (radius * 0.09) * dir
local cx = x + kick
local cy = y + radius * 0.04
-- Large, clean circular arrow ring
local r_arc = radius * 0.52
local thick = math.max(2.1, radius * 0.076)
-- Arrowhead sits cleanly at top-center; arc sweeps 265 deg behind it
local a_tip = math.rad(-90 + dir * 8)
    local a_start = a_tip + dir * math.rad(10)
    local a_end = a_start + dir * math.rad(285)
local arc = rounded_arc_path(cx, cy, r_arc, thick, a_start, a_end)
-- Clean tangent-aligned arrowhead
local tip_x = cx + r_arc * math.cos(a_tip)
local tip_y = cy + r_arc * math.sin(a_tip)
    local a_dir = a_tip - dir * math.rad(15)
    local tx = dir * math.sin(a_dir)
    local ty = -dir * math.cos(a_dir)
    local rx = math.cos(a_tip)
    local ry = math.sin(a_tip)
    local forward_tip = thick * 1.75
    local back = thick * 0.40
    local wing = thick * 1.85
    local arrow_pts = {
        { tip_x + tx * forward_tip, tip_y + ty * forward_tip },
        { tip_x - tx * back + rx * wing, tip_y - ty * back + ry * wing },
        { tip_x - tx * back - rx * wing, tip_y - ty * back - ry * wing },
    }
local arrow = rounded_poly_path(arrow_pts, thick * 0.32)
-- Pure vector "10" centered mathematically inside the arc
local num_h = radius * 0.34
local num_stroke = math.max(1.8, radius * 0.068)
local cr_num = num_stroke * 0.45
-- "1" stem + small top flag
local x_one = cx - radius * 0.135
local y_num = cy + radius * 0.02
local one_stem = rounded_poly_path({
{ x_one - num_stroke * 0.5, y_num - num_h * 0.5 },
{ x_one + num_stroke * 0.5, y_num - num_h * 0.5 },
{ x_one + num_stroke * 0.5, y_num + num_h * 0.5 },
{ x_one - num_stroke * 0.5, y_num + num_h * 0.5 },
}, cr_num)
local one_flag = rounded_poly_path({
{ x_one - num_stroke * 1.35, y_num - num_h * 0.30 },
{ x_one + num_stroke * 0.35, y_num - num_h * 0.50 },
{ x_one + num_stroke * 0.35, y_num - num_h * 0.24 },
{ x_one - num_stroke * 1.35, y_num - num_h * 0.06 },
}, cr_num * 0.8)
-- "0" stadium pill ring
local x_zero = cx + radius * 0.095
local zero_w = radius * 0.22
local zero_ring = stadium_ring_path(x_zero, y_num, zero_w, num_h, num_stroke)
local full_path = table.concat({ arc, arrow, one_stem, one_flag, zero_ring }, " ")
return vec_wrap(full_path, "FFFFFF", "00")
end
-- ==========================================
-- TMPLAYER FROSTED DISC BUTTON
-- ==========================================
local function draw_circle(x, y, radius, hover_t, pulse)
local t = ease_out(hover_t or 0)
local r = radius * lerp(1.0, 1.045, t) * (pulse or 1.0)
local k = 0.5522848 * r
local c_val = math.floor(lerp(11, 145, t))
local fill_color = (t <= 0.02) and mat_c.bg or string.format("%02X%02X%02X", c_val, c_val, c_val)
local alpha_val = math.floor(lerp(0x72, 0x56, t))
local fill_alpha = string.format("%02X", alpha_val)
local bord = math.max(1.1, r * 0.032)
local ring_alpha_val = math.floor(lerp(0xA8, 0x65, t))
local ring_alpha = string.format("%02X", ring_alpha_val)
local path = string.format(
"m %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f c",
r, 0,
r + k, 0, 2 * r, r - k, 2 * r, r,
2 * r, r + k, r + k, 2 * r, r, 2 * r,
r - k, 2 * r, 0, r + k, 0, r,
0, r - k, r - k, 0, r, 0
)
return string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord%.2f\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]],
x - r, y - r, bord,
mat_c.bord, scale_ass_alpha(ring_alpha), fill_color, scale_ass_alpha(fill_alpha), path
)
end
-- ==========================================
-- ANIMATION TIMERS
-- ==========================================
local function stop_animation()
if animation_timer then
animation_timer:kill()
animation_timer = nil
end
end
local function stop_hover_animation()
if hover_timer then
hover_timer:kill()
hover_timer = nil
end
last_hover_tick = nil
end
local function stop_click_animation()
if click_timer then
click_timer:kill()
click_timer = nil
end
click_anims = {}
end
local function trigger_click_anim(index)
click_anims[index] = mp.get_time()
if click_timer then
return
end
click_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
local now = mp.get_time()
local active = false
for idx, start_t in pairs(click_anims) do
if now - start_t >= CLICK_DURATION then
click_anims[idx] = nil
else
active = true
end
end
if not active then
stop_click_animation()
end
render()
end)
end
local function ensure_hover_animation()
if hover_timer then
return
end
last_hover_tick = mp.get_time()
hover_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
local now = mp.get_time()
local dt = now - (last_hover_tick or now)
last_hover_tick = now
local step = dt / HOVER_DURATION
local active = false
for i = 1, 5 do
local target = (hovered_index == i) and 1 or 0
local current = hover_progress[i]
if current ~= target then
if current < target then
hover_progress[i] = math.min(target, current + step)
else
hover_progress[i] = math.max(target, current - step)
end
active = true
end
end
if not active then
stop_hover_animation()
end
render()
end)
end
local function start_animation(from, to)
stop_animation()
transition = { from = from, to = to, start = mp.get_time() }
if target_alpha <= 0 then
transition = nil
return
end
animation_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
if not transition then
stop_animation()
return
end
if mp.get_time() - transition.start >= ANIMATION_DURATION then
transition = nil
stop_animation()
end
render()
end)
render()
end
-- ==========================================
-- MAIN RENDER
-- ==========================================
render = function()
if ui_alpha <= 0.001 then
ui.data = ""
ui:update()
return
end
local w, h = mp.get_osd_size()
if not w or not h or w <= 0 or h <= 0 then
return
end
local scale = get_scale(w, h)
local cx = w / 2
local cy = h / 2
local positions, radii = compute_layout(cx, cy, scale)
local now = mp.get_time()
local output = {}
local center_pulse = 1.0
if transition then
local pt = clamp((now - transition.start) / ANIMATION_DURATION, 0, 1)
center_pulse = 1.0 - 0.045 * press_curve(pt)
end
local click_t = { 0, 0, 0, 0, 0 }
local press_scale = { 1, 1, 1, 1, 1 }
for i = 1, 5 do
if click_anims[i] then
local ct = clamp((now - click_anims[i]) / CLICK_DURATION, 0, 1)
click_t[i] = ct
press_scale[i] = 1.0 - 0.085 * press_curve(ct)
end
end
local btn_radii = {}
for i, pos_x in ipairs(positions) do
local base_r = radii[i]
local p = ((i == 3) and center_pulse or 1.0) * press_scale[i]
output[#output + 1] = draw_circle(pos_x, cy, base_r, hover_progress[i], p)
local ht = ease_out(hover_progress[i] or 0)
btn_radii[i] = base_r * lerp(1.0, 1.035, ht) * p
end
local pos1, pos2, pos3, pos4, pos5 = unpack(positions)
local rad1, rad2, rad3, rad4, rad5 = unpack(btn_radii)
local ct1, ct2, _, ct4, ct5 = unpack(click_t)
local skip_kick_1 = -press_curve(ct1) * (rad1 * 0.11)
local skip_kick_5 =  press_curve(ct5) * (rad5 * 0.11)
output[#output + 1] = draw_skip_icon(pos1 + skip_kick_1, cy, rad1, false)
output[#output + 1] = draw_seek_icon(pos2, cy, rad2, true, ct2)
output[#output + 1] = draw_play_pause(pos3, cy, rad3)
output[#output + 1] = draw_seek_icon(pos4, cy, rad4, false, ct4)
output[#output + 1] = draw_skip_icon(pos5 + skip_kick_5, cy, rad5, true)
ui.res_x = w
ui.res_y = h
ui.data = table.concat(output, "\n")
ui:update()
    local rr1,rr2,rr3,rr4,rr5=unpack(radii)
    local max_r=rr3*1.06
    mp.set_mouse_area(pos1-rr1*1.06,cy-max_r,pos5+rr5*1.06,cy+max_r,"player-ui")
end
local function stop_fade_animation() if fade_timer then fade_timer:kill() fade_timer=nil end last_fade_tick=nil end
local function ensure_fade_animation() if fade_timer then return end last_fade_tick=mp.get_time() fade_timer=mp.add_periodic_timer(FRAME_INTERVAL,function() local now=mp.get_time() local dt=now-(last_fade_tick or now) last_fade_tick=now local step=dt/FADE_DURATION if ui_alpha<target_alpha then ui_alpha=math.min(target_alpha,ui_alpha+step) elseif ui_alpha>target_alpha then ui_alpha=math.max(target_alpha,ui_alpha-step) end if ui_alpha<=0.001 and target_alpha==0.0 then ui_alpha=0.0 hovered_index=nil for i=1,5 do hover_progress[i]=0 end stop_hover_animation() stop_click_animation() stop_animation() transition=nil mp.set_mouse_area(0,0,0,0,"player-ui") stop_fade_animation()
elseif math.abs(ui_alpha - target_alpha) <= 0.001 then
ui_alpha = target_alpha
stop_fade_animation()
end
render()
end)
end
local function hide_controls()
target_alpha = 0.0
ensure_fade_animation()
end
local function schedule_hide()
if hide_timer then
hide_timer:kill()
end
hide_timer = mp.add_timeout(HIDE_DELAY, hide_controls)
end
local function show_controls()
    if mp.get_property_bool("user-data/menu-open", false) then return end
target_alpha = 1.0
if ui_alpha ~= target_alpha then
ensure_fade_animation()
else
render()
end
schedule_hide()
end
-- ==========================================
-- MOUSE MOVEMENT & HOVER DETECTION
-- ==========================================
local function update_hover()
local mx, my = mp.get_mouse_pos()
local w, h = mp.get_osd_size()
if not mx or not my or not w or not h or w <= 0 or h <= 0 then
if hovered_index ~= nil then
hovered_index = nil
ensure_hover_animation()
end
return
end
local scale = get_scale(w, h)
local positions, radii = compute_layout(w / 2, h / 2, scale)
local cy = h / 2
local found = nil
for i, x in ipairs(positions) do
local r = radii[i]
local dx = mx - x
local dy = my - cy
if dx * dx + dy * dy <= r * r then
found = i
break
end
end
if found ~= hovered_index then
hovered_index = found
ensure_hover_animation()
end
end
local function on_mouse_move()
    if mp.get_property_bool("user-data/menu-open", false) then return end
update_hover()
show_controls()
end
-- ==========================================
-- BUTTON INTERACTION
-- ==========================================
local function handle_click(seek_amount)
    if mp.get_property_bool("user-data/menu-open", false) then return end
local mx, my = mp.get_mouse_pos()
if not mx or not my then
return
end
if target_alpha <= 0.5 then
show_controls()
return
end
local w, h = mp.get_osd_size()
local scale = get_scale(w, h)
local cx = w / 2
local cy = h / 2
local positions, radii = compute_layout(cx, cy, scale)
for i, x in ipairs(positions) do
local radius = radii[i]
local dx = mx - x
local dy = my - cy
if dx * dx + dy * dy <= radius * radius then
if i == 1 then
trigger_click_anim(1)
mp.commandv("playlist-prev")
elseif i == 2 then
trigger_click_anim(2)
mp.commandv("seek", tostring(-seek_amount), "exact")
mp.commandv("script-message", "seek-zoom-pulse")
mp.commandv("script-message", "osd-seek-pill", tostring(-seek_amount))
elseif i == 3 then
mp.commandv("cycle", "pause")
elseif i == 4 then
trigger_click_anim(4)
mp.commandv("seek", tostring(seek_amount), "exact")
mp.commandv("script-message", "seek-zoom-pulse")
mp.commandv("script-message", "osd-seek-pill", tostring(seek_amount))
elseif i == 5 then
trigger_click_anim(5)
mp.commandv("playlist-next")
end
schedule_hide()
return
end
end
schedule_hide()
end
local function on_click()
handle_click(SEEK_BIG)
end
local function on_click_small_seek()
handle_click(SEEK_SMALL)
end
-- ==========================================
-- PROPERTY OBSERVERS
-- ==========================================
mp.observe_property("pause", "bool", function(_, paused)
if paused == nil or paused == last_pause then
return
end
local previous = last_pause
last_pause = paused
start_animation(previous, paused)
end)
mp.observe_property("user-data/matugen-theme", "bool", function() sync_mat_hud(true); render() end)
mp.add_periodic_timer(1.5, function() if mp.get_property_bool("user-data/matugen-theme", false) then local oa = mat_c.acc; sync_mat_hud(false); if mat_c.acc ~= oa then render() end end end)
mp.observe_property("user-data/menu-open", "bool", function(_, v) if v then hovered_index = nil; ui_alpha = 0.0; target_alpha = 0.0; stop_fade_animation(); render() else mp.add_timeout(0.01, show_controls) end end)
mp.observe_property("osd-dimensions", "native", render)
-- ==========================================
-- EVENTS
-- ==========================================
mp.add_forced_key_binding("MOUSE_MOVE", on_mouse_move, "player-ui-mouse-move")
mp.add_forced_key_binding("MBTN_LEFT", on_click, "player-ui")
mp.add_forced_key_binding("Shift+MBTN_LEFT", on_click_small_seek, "player-ui-small-seek")
mp.register_event("file-loaded", function()
stop_animation()
stop_hover_animation()
stop_click_animation()
transition = nil
hovered_index = nil
for i = 1, 5 do
hover_progress[i] = 0
end
last_pause = mp.get_property_bool("pause", false)
show_controls()
end)
mp.register_event("video-reconfig", render)
-- ==========================================
-- INITIALIZATION
-- ==========================================
show_controls()
