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
local HOVER_DURATION = 0.16
local FADE_DURATION = 0.250
local FRAME_INTERVAL = 1 / 60

local MARGIN_X = 24
local BOTTOM_PILL_Y = 22
local BOTTOM_PILL_H = 38
local SEEKBAR_GAP_ABOVE_PILLS = 16
local TEXT_FONT = "Inter"

local ui = mp.create_osd_overlay("ass-events")
ui.z = 5
local ui_alpha, target_alpha = 0.0, 0.0
local hide_timer, hover_timer, fade_timer, scrub_timer = nil, nil, nil, nil

local is_hovering_bar = false
local is_hovering_time = false
local is_dragging = false
local hover_progress = 0.0
local hover_ratio = nil
local show_remaining = true

local click_bound = false
local last_hover_tick, last_fade_tick = nil, nil

local thumbfast = { width = 0, height = 0, disabled = true, available = false }
local thumb_visible = false
local render

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
local function lerp(a, b, t) return a + (b - a) * t end
local function ease_out(t) local u = 1 - clamp(t, 0, 1); return 1 - u * u * u end
local function ease_in_out(t)
    t = clamp(t, 0, 1)
    if t < 0.5 then return 4 * t * t * t end
    local f = -2 * t + 2
    return 1 - (f * f * f) / 2
end
local function get_scale(w, h) return clamp(math.min(w / 1280, h / 720), 0.70, 1.45) * 1.25 end

local function scale_ass_alpha(hex_alpha)
    local base_a = tonumber(hex_alpha or "00", 16) or 0
    local opacity = (1.0 - base_a / 255.0) * ease_in_out(ui_alpha)
    return string.format("%02X", math.floor(255 * (1.0 - clamp(opacity, 0.0, 1.0)) + 0.5))
end

local function format_time(sec)
    if not sec or sec < 0 then sec = 0 end
    local total = math.floor(sec + 0.5)
    local hrs = math.floor(total / 3600)
    local mins = math.floor((total % 3600) / 60)
    local secs = total % 60
    if hrs > 0 then
        return string.format("%d:%02d:%02d", hrs, mins, secs)
    else
        return string.format("%d:%02d", mins, secs)
    end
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

local function rounded_rect_path(w, h, r)
    r = math.min(r, w * 0.5, h * 0.5)
    local k = 0.5522848 * r
    return table.concat({
        string.format("m %.2f %.2f", r, 0),
        string.format("l %.2f %.2f", w - r, 0),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", w - r + k, 0, w, r - k, w, r),
        string.format("l %.2f %.2f", w, h - r),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", w, h - r + k, w - r + k, h, w - r, h),
        string.format("l %.2f %.2f", r, h),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f", r - k, h, 0, h - r + k, 0, h - r),
        string.format("l %.2f %.2f", 0, r),
        string.format("b %.2f %.2f %.2f %.2f %.2f %.2f c", 0, r - k, r - k, 0, r, 0),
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

local function draw_bottom_gradient(w, h, scale)
    local grad_h = math.floor(170 * scale)
    local blur = math.floor(65 * scale)
    local y = h - grad_h + blur * 0.45
    local rect_h = grad_h + blur * 2
    return string.format(
        [[{\an7\pos(%d,%.1f)\p1\bord0\shad0\blur%d\1c&H000000&\1a&H%s&}m 0 0 l %d 0 %d %d 0 %d c{\p0}]],
        -blur, y, blur, scale_ass_alpha("68"), w + blur * 2, w + blur * 2, rect_h, rect_h
    )
end

local function compute_layout(w, h, scale)
    local mx = MARGIN_X * scale
    local bar_w = math.max(100, w - mx * 2)
    local pills_top = h - (BOTTOM_PILL_Y * scale) - (BOTTOM_PILL_H * scale)
    local ht = ease_out(hover_progress)
    local bar_h = lerp(4.0, 6.2, ht) * scale
    local thumb_r = lerp(6.2, 8.2, ht) * scale
    local bar_cy = pills_top - (SEEKBAR_GAP_ABOVE_PILLS * scale)
    local bar_y = bar_cy - bar_h * 0.5
    local meta_y = bar_cy - (20 * scale)
    local title_y = meta_y - (26 * scale)
    return {
        mx = mx, bar_x = mx, bar_y = bar_y, bar_cy = bar_cy,
        bar_w = bar_w, bar_h = bar_h, thumb_r = thumb_r,
        meta_y = meta_y, title_y = title_y, ht = ht,
    }
end

local function get_chapter_segments(duration)
    if not duration or duration <= 0 then
        return { { start_r = 0.0, end_r = 1.0 } }
    end
    local chapters = mp.get_property_native("chapter-list") or {}
    if #chapters <= 1 then
        return { { start_r = 0.0, end_r = 1.0 } }
    end
    local points = { 0.0 }
    for i = 1, #chapters do
        local t = chapters[i].time or 0
        if t > 0.5 and t < (duration - 0.5) then
            local r = clamp(t / duration, 0.0, 1.0)
            if r - points[#points] > 0.006 then
                points[#points + 1] = r
            end
        end
    end
    points[#points + 1] = 1.0
    local segs = {}
    for i = 1, #points - 1 do
        segs[#segs + 1] = { start_r = points[i], end_r = points[i + 1] }
    end
    return segs
end

local function hide_thumbfast()
    if thumb_visible then
        mp.commandv("script-message-to", "thumbfast", "clear")
        thumb_visible = false
    end
end

local function update_thumbfast(target_sec, center_x, bar_y, w, scale)
    if not thumbfast.available or thumbfast.disabled or thumbfast.width <= 0 or thumbfast.height <= 0 then
        return nil
    end
    local pad = 12 * scale
    local label_h = 26 * scale
    local tx = math.floor(clamp(center_x - thumbfast.width * 0.5, pad, w - thumbfast.width - pad))
    local ty = math.floor(bar_y - thumbfast.height - label_h - 14 * scale)
    if ty < pad then ty = pad end
    mp.commandv("script-message-to", "thumbfast", "thumb", tostring(target_sec), tostring(tx), tostring(ty))
    thumb_visible = true
    return { x = tx, y = ty, w = thumbfast.width, h = thumbfast.height }
end

local function escape_ass(str)
    local lb = string.char(123)
    local rb = string.char(125)
    local bs = string.char(92)
    return str:gsub(lb, bs .. lb):gsub(rb, bs .. rb)
end

render = function()

    if ui_alpha <= 0.001 then
        hide_thumbfast()
        ui.data = ""
        ui:update()
        return
    end

    local w, h = mp.get_osd_size()
    if not w or not h or w <= 0 or h <= 0 then
        return
    end

    local scale = get_scale(w, h)
    local geo = compute_layout(w, h, scale)

    local duration = mp.get_property_number("duration", 0) or 0
    local pos = mp.get_property_number("time-pos", 0) or 0
    local progress = (duration > 0) and clamp(pos / duration, 0.0, 1.0) or 0.0
    if is_dragging and hover_ratio then
        progress = hover_ratio
        pos = duration * progress
    end

    local parts = { draw_bottom_gradient(w, h, scale) }

    local raw_title = mp.get_property("filename/no-ext", "") or mp.get_property("media-title", "") or ""
    if raw_title ~= "" then
        local title_fs = math.floor(20 * scale + 0.5)
        parts[#parts + 1] = string.format(
            [[{\an1\pos(%.2f,%.2f)\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
            geo.mx, geo.title_y, TEXT_FONT, title_fs, scale_ass_alpha("00"), escape_ass(raw_title)
        )
    end

    local meta_fs = math.floor(13.5 * scale + 0.5)
    local elapsed_str = format_time(pos)
    local chap_title = mp.get_property("chapter-metadata/by-key/title", "") or ""
    if chap_title == "" then
        local chap_idx = mp.get_property_number("chapter", -1)
        local chap_count = mp.get_property_number("chapters", 0) or 0
        if chap_idx and chap_idx >= 0 and chap_count > 0 then
            chap_title = string.format("Chapter %d of %d", chap_idx + 1, chap_count)
        end
    end

    local left_meta = elapsed_str
    if chap_title ~= "" then
        left_meta = elapsed_str .. "  ·  " .. chap_title
    end

    parts[#parts + 1] = string.format(
        [[{\an1\pos(%.2f,%.2f)\fn%s\fs%d\b0\bord0\shad0\1c&HD8D8D8&\1a&H%s&}%s]],
        geo.mx, geo.meta_y, TEXT_FONT, meta_fs, scale_ass_alpha("12"), escape_ass(left_meta)
    )

    local right_str = ""
    if duration > 0 then
        if show_remaining then
            right_str = "-" .. format_time(math.max(0, duration - pos))
        else
            right_str = format_time(duration)
        end
    end
    if right_str ~= "" then
        local r_alpha = is_hovering_time and "00" or "12"
        parts[#parts + 1] = string.format(
            [[{\an3\pos(%.2f,%.2f)\fn%s\fs%d\b0\bord0\shad0\1c&HD8D8D8&\1a&H%s&}%s]],
            w - geo.mx, geo.meta_y, TEXT_FONT, meta_fs, scale_ass_alpha(r_alpha), right_str
        )
    end

    local segs = get_chapter_segments(duration)
    local cut_gap = (#segs > 1) and (3.2 * scale) or 0
    local half_gap = cut_gap * 0.5
    local base_alpha = scale_ass_alpha("78")
    local hover_alpha = scale_ass_alpha("4A")
    local fill_alpha = scale_ass_alpha("00")
    local active_hover_r = (is_hovering_bar or is_dragging) and hover_ratio or nil

    for i, seg in ipairs(segs) do
        local sx1 = geo.bar_x + seg.start_r * geo.bar_w + (i > 1 and half_gap or 0)
local sx2 = geo.bar_x + seg.end_r * geo.bar_w - (i < #segs and half_gap or 0)
local sw = sx2 - sx1
if sw > 1.5 then
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&H6A6A6A&\1a&H%s&}%s{\p0}]],
sx1, geo.bar_y, base_alpha, stadium_path(sw, geo.bar_h)
)
if active_hover_r and active_hover_r > seg.start_r and active_hover_r > progress then
local h_end_x = geo.bar_x + math.min(active_hover_r, seg.end_r) * geo.bar_w - (i < #segs and active_hover_r >= seg.end_r and half_gap or 0)
local hw = h_end_x - sx1
if hw > 0.8 then
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&H9E9E9E&\1a&H%s&}%s{\p0}]],
sx1, geo.bar_y, hover_alpha, stadium_path(hw, geo.bar_h)
)
end
end
if progress > seg.start_r then
local f_end_x = geo.bar_x + math.min(progress, seg.end_r) * geo.bar_w - (i < #segs and progress >= seg.end_r and half_gap or 0)
local fw = f_end_x - sx1
if fw > 0.8 then
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&H%s&\1a&H%s&}%s{\p0}]],
sx1, geo.bar_y, mat_c.acc, fill_alpha, stadium_path(fw, geo.bar_h)
)
end
end
end
end
local thumb_cx = geo.bar_x + progress * geo.bar_w
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&H%s&\1a&H%s&}%s{\p0}]],
thumb_cx - geo.thumb_r, geo.bar_cy - geo.thumb_r, mat_c.acc, fill_alpha, circle_path(geo.thumb_r)
)
if active_hover_r and duration > 0 then
local target_sec = active_hover_r * duration
local hover_cx = geo.bar_x + active_hover_r * geo.bar_w
local tbox = update_thumbfast(target_sec, hover_cx, geo.bar_y, w, scale)
local pill_text = format_time(target_sec)
local p_fs = math.floor(12.5 * scale + 0.5)
local pw = math.max(54, #pill_text * 8.5 + 22) * scale
local ph = 26 * scale
local px = clamp(hover_cx - pw * 0.5, geo.mx, w - geo.mx - pw)
local py = geo.bar_y - ph - 12 * scale
if tbox then
local frame_pad = 3 * scale
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord1.2\shad0\3c&HD4D4D4&\3a&H%s&\1c&H0B0B0B&\1a&H%s&}%s{\p0}]],
tbox.x - frame_pad, tbox.y - frame_pad,
scale_ass_alpha("90"), scale_ass_alpha("40"),
rounded_rect_path(tbox.w + frame_pad * 2, tbox.h + frame_pad * 2, 6 * scale)
)
end
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord1.1\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]],
px, py, mat_c.bord, scale_ass_alpha("95"), mat_c.bg, scale_ass_alpha("50"), stadium_path(pw, ph)
)
parts[#parts + 1] = string.format(
[[{\an5\pos(%.2f,%.2f)\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
px + pw * 0.5, py + ph * 0.5, TEXT_FONT, p_fs, scale_ass_alpha("00"), pill_text
)
else
hide_thumbfast()
end
ui.res_x = w
ui.res_y = h
ui.data = table.concat(parts, "\n")
ui:update()
end
local function stop_hover_animation()
if hover_timer then hover_timer:kill(); hover_timer = nil end
last_hover_tick = nil
end
local function ensure_hover_animation()
if hover_timer then return end
last_hover_tick = mp.get_time()
hover_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
local now = mp.get_time()
local dt = now - (last_hover_tick or now)
last_hover_tick = now
local step = dt / HOVER_DURATION
local tgt = (is_hovering_bar or is_dragging) and 1.0 or 0.0
if hover_progress < tgt then
hover_progress = math.min(tgt, hover_progress + step)
elseif hover_progress > tgt then
hover_progress = math.max(tgt, hover_progress - step)
else
stop_hover_animation()
end
render()
end)
end
local function stop_fade_animation()
if fade_timer then fade_timer:kill(); fade_timer = nil end
last_fade_tick = nil
end
local function ensure_fade_animation()
if fade_timer then return end
last_fade_tick = mp.get_time()
fade_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
local now = mp.get_time()
local dt = now - (last_fade_tick or now)
last_fade_tick = now
local step = dt / FADE_DURATION
if ui_alpha < target_alpha then
ui_alpha = math.min(target_alpha, ui_alpha + step)
elseif ui_alpha > target_alpha then
ui_alpha = math.max(target_alpha, ui_alpha - step)
end
if ui_alpha <= 0.001 and target_alpha == 0.0 and not is_dragging then
ui_alpha = 0.0
is_hovering_bar = false
is_hovering_time = false
hover_ratio = nil
hover_progress = 0.0
hide_thumbfast()
stop_hover_animation()
stop_fade_animation()
elseif math.abs(ui_alpha - target_alpha) <= 0.001 then
ui_alpha = target_alpha
stop_fade_animation()
end
render()
end)
end
local function hide_controls()
if is_dragging then return end
target_alpha = 0.0
ensure_fade_animation()
end
local function schedule_hide()
if hide_timer then hide_timer:kill() end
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
local function seek_to_ratio(r)
local duration = mp.get_property_number("duration", 0) or 0
if duration > 0 then
mp.commandv("seek", tostring(clamp(r, 0.0, 1.0) * duration), "absolute+keyframes")
end
end
local function stop_scrubbing()
if scrub_timer then scrub_timer:kill(); scrub_timer = nil end
if is_dragging then
is_dragging = false
ensure_hover_animation()
schedule_hide()
end
end
local function on_bar_down()
    if mp.get_property_bool("user-data/menu-open", false) then return end
    if menu_locked then return end
    if menu_locked then return end
if target_alpha <= 0.5 then show_controls(); return end
if is_hovering_time then
show_remaining = not show_remaining
render()
schedule_hide()
return
end
if not is_hovering_bar then return end
is_dragging = true
ensure_hover_animation()
local mx, _ = mp.get_mouse_pos()
local w, h = mp.get_osd_size()
if mx and w and h and w > 0 and h > 0 then
local geo = compute_layout(w, h, get_scale(w, h))
hover_ratio = clamp((mx - geo.bar_x) / geo.bar_w, 0.0, 1.0)
seek_to_ratio(hover_ratio)
render()
end
if not scrub_timer then
scrub_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
if not is_dragging then stop_scrubbing(); return end
local cmx, _ = mp.get_mouse_pos()
local cw, ch = mp.get_osd_size()
if cmx and cw and ch and cw > 0 and ch > 0 then
local cgeo = compute_layout(cw, ch, get_scale(cw, ch))
local nr = clamp((cmx - cgeo.bar_x) / cgeo.bar_w, 0.0, 1.0)
if math.abs(nr - (hover_ratio or -1)) > 0.001 then
hover_ratio = nr
seek_to_ratio(nr)
render()
end
end
schedule_hide()
end)
end
end
local function sync_click_binding(active)
if active and not click_bound then
mp.add_forced_key_binding("MBTN_LEFT", "seekbar-click", function(tbl)
if tbl.event == "down" then on_bar_down()
elseif tbl.event == "up" then stop_scrubbing() end
end, { complex = true })
click_bound = true
elseif not active and click_bound and not is_dragging then
mp.remove_key_binding("seekbar-click")
click_bound = false
end
end
local function on_mouse_move()
    if mp.get_property_bool("user-data/menu-open", false) then return end
local mx, my = mp.get_mouse_pos()
local w, h = mp.get_osd_size()
if mx and my and w and h and w > 0 and h > 0 then
local scale = get_scale(w, h)
local geo = compute_layout(w, h, scale)
local hit_pad = 12 * scale
local on_bar = (mx >= geo.bar_x - 6 * scale)
and (mx <= geo.bar_x + geo.bar_w + 6 * scale)
and (my >= geo.bar_cy - hit_pad)
and (my <= geo.bar_cy + hit_pad)
local on_time = (mx >= w - geo.mx - 85 * scale)
and (mx <= w - geo.mx + 6 * scale)
and (my >= geo.meta_y - 18 * scale)
and (my <= geo.meta_y + 4 * scale)
if on_bar then
hover_ratio = clamp((mx - geo.bar_x) / geo.bar_w, 0.0, 1.0)
elseif not is_dragging then
hover_ratio = nil
end
if on_bar ~= is_hovering_bar or on_time ~= is_hovering_time then
is_hovering_bar = on_bar
is_hovering_time = on_time
sync_click_binding(on_bar or on_time or is_dragging)
ensure_hover_animation()
end
end
show_controls()
end
mp.register_script_message("thumbfast-info", function(json)
local utils = require "mp.utils"
local data = utils.parse_json(json)
if type(data) == "table" then
thumbfast = data
end
end)
mp.observe_property("time-pos", "number", function()
if ui_alpha > 0.001 and not is_dragging then
render()
end
end)
mp.observe_property("duration", "number", render)
mp.observe_property("chapter", "number", render)
mp.observe_property("chapter-list", "native", render)
mp.observe_property("filename/no-ext", "string", render)
mp.observe_property("mouse-pos", "native", function(_, pos)
if pos and pos.x and pos.y then
on_mouse_move()
end
end)
mp.observe_property("user-data/menu-open", "bool", function(_, v) if v then hide_controls() end end)
mp.observe_property("user-data/menu-open", "bool", function(_, v) if v then is_hovering_bar = false; is_hovering_time = false; stop_scrubbing(); sync_click_binding(false); ui_alpha = 0.0; target_alpha = 0.0; stop_fade_animation(); render() else mp.add_timeout(0.01, show_controls) end end)
mp.observe_property("user-data/matugen-theme", "bool", function() sync_mat_hud(true); render() end)
mp.add_periodic_timer(1.5, function() if mp.get_property_bool("user-data/matugen-theme", false) then local oa = mat_c.acc; sync_mat_hud(false); if mat_c.acc ~= oa then render() end end end)
mp.observe_property("osd-dimensions", "native", render)
mp.register_event("file-loaded", function()
stop_scrubbing()
show_controls()
end)
mp.register_event("video-reconfig", render)
show_controls()
