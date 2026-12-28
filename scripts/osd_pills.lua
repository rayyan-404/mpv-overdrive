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

local SEEK_DUR, STATUS_HOLD, STATUS_FADE, LIST_HOLD, LIST_FADE, TEXT_FONT = 0.92, 1.15, 0.34, 2.50, 0.36, "Inter"
local ui = mp.create_osd_overlay("ass-events"); ui.z = 15
local seek_state, status_state, list_state, anim_active, initialized = nil, nil, nil, false, false
local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
local function lerp(a, b, t) return a + (b - a) * t end
local function ease_out(t) return math.sin(clamp(t, 0, 1) * math.pi * 0.5) end
local function ease_in_out(t) t = clamp(t, 0, 1); return t < 0.5 and 4 * t * t * t or 1 - ((-2 * t + 2) ^ 3) / 2 end
local function get_scale(w, h) return clamp(math.min(w / 1280, h / 720), 0.70, 1.45) * 1.25 end
local function fmt_ts(s) s = math.max(0, math.floor((s or 0) + 0.5)); local h, m, sec = math.floor(s / 3600), math.floor((s % 3600) / 60), s % 60; return h > 0 and string.format("%02d:%02d:%02d", h, m, sec) or string.format("%02d:%02d", m, sec) end
local function esc_ass(s) return tostring(s or ""):gsub("{", "\\{"):gsub("}", "\\}") end
local function rounded_rect_path(w, h, r) r = math.min(r, w * 0.5, h * 0.5); local k = 0.5522848 * r; return string.format("m %.2f 0 l %.2f 0 b %.2f 0 %.2f %.2f %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f b %.2f %.2f 0 %.2f 0 %.2f l 0 %.2f b 0 %.2f %.2f 0 %.2f 0 c", r, w-r, w-r+k, w, r-k, w, r, w, h-r, w, h-r+k, w-r+k, h, w-r, h, r, h, r-k, h, h-r+k, h-r, r, r-k, r-k, r) end
local function stadium_path(w, h) return rounded_rect_path(w, h, h * 0.5) end
local function draw_pill_icon(kind, cx, cy, s, alpha_hex)
    local st = 1.35 * s
    local k = 0.5522848
    local path = ""
    if kind == "vol" or kind == "vol_low" or kind == "vol_med" or kind == "vol_high" or kind == "mute" then
        path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - 5.4*s, cy - 2.0*s, cx - 2.8*s, cy - 2.0*s, cx + 0.4*s, cy - 4.6*s,
            cx + 0.4*s, cy + 4.6*s, cx - 2.8*s, cy + 2.0*s, cx - 5.4*s, cy + 2.0*s)
        if kind == "mute" then
            path = path .. " " .. string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx + 2.0*s, cy - 2.2*s, cx + 6.0*s, cy + 1.4*s, cx + 5.2*s, cy + 2.2*s, cx + 1.2*s, cy - 1.4*s)
            path = path .. " " .. string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx + 5.2*s, cy - 2.2*s, cx + 6.0*s, cy - 1.4*s, cx + 2.0*s, cy + 2.2*s, cx + 1.2*s, cy + 1.4*s)
        else
            path = path .. " " .. string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx + 1.8*s, cy - 2.0*s, cx + 3.0*s, cy - 2.0*s, cx + 3.0*s, cy + 2.0*s, cx + 1.8*s, cy + 2.0*s)
            if kind == "vol_med" or kind == "vol_high" or kind == "vol" then
                path = path .. " " .. string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx + 3.8*s, cy - 3.3*s, cx + 5.0*s, cy - 3.3*s, cx + 5.0*s, cy + 3.3*s, cx + 3.8*s, cy + 3.3*s)
            end
            if kind == "vol_high" or kind == "vol" then
                path = path .. " " .. string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx + 5.8*s, cy - 4.6*s, cx + 7.0*s, cy - 4.6*s, cx + 7.0*s, cy + 4.6*s, cx + 5.8*s, cy + 4.6*s)
            end
        end
    elseif kind == "sub" or kind == "sub_off" then
        local hw, hh = 5.8*s, 4.4*s
        path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - hw, cy - hh, cx + hw, cy - hh, cx + hw, cy + hh, cx - hw, cy + hh,
            cx - hw + st, cy - hh + st, cx - hw + st, cy + hh - st, cx + hw - st, cy + hh - st, cx + hw - st, cy - hh + st,
            cx - 3.0*s, cy + 0.8*s, cx + 3.0*s, cy + 0.8*s, cx + 3.0*s, cy + 2.1*s, cx - 3.0*s, cy + 2.1*s)
        if kind == "sub_off" then path = path .. string.format(" m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx - 6.8*s, cy - 4.6*s, cx - 5.6*s, cy - 5.6*s, cx + 6.8*s, cy + 4.6*s, cx + 5.6*s, cy + 5.6*s) end
    elseif kind == "aud" then
        local ro, ri = 5.2*s, 3.8*s
        path = string.format("m %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f l %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f c",
            cx - ro, cy + 1.4*s, cx - ro, cy - 0.2*s, cx - ro, cy - 0.2*s - k*ro, cx - k*ro, cy - 0.2*s - ro, cx, cy - 0.2*s - ro,
            cx + k*ro, cy - 0.2*s - ro, cx + ro, cy - 0.2*s - k*ro, cx + ro, cy - 0.2*s, cx + ro, cy + 1.4*s, cx + ri, cy + 1.4*s, cx + ri, cy - 0.2*s,
            cx + ri, cy - 0.2*s - k*ri, cx + k*ri, cy - 0.2*s - ri, cx, cy - 0.2*s - ri, cx - k*ri, cy - 0.2*s - ri, cx - ri, cy - 0.2*s - k*ri, cx - ri, cy - 0.2*s, cx - ri, cy + 1.4*s)
        path = path .. string.format(" m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - ro, cy + 0.4*s, cx - ro + 2.1*s, cy + 0.4*s, cx - ro + 2.1*s, cy + 4.6*s, cx - ro, cy + 4.6*s,
            cx + ro - 2.1*s, cy + 0.4*s, cx + ro, cy + 0.4*s, cx + ro, cy + 4.6*s, cx + ro - 2.1*s, cy + 4.6*s)
    elseif kind == "speed" then
        local ro, ri = 5.2*s, 3.8*s
        path = string.format("m %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f l %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - ro, cy + 2.5*s, cx - ro, cy + 0.5*s, cx - ro, cy + 0.5*s - k*ro, cx - k*ro, cy + 0.5*s - ro, cx, cy + 0.5*s - ro,
            cx + k*ro, cy + 0.5*s - ro, cx + ro, cy + 0.5*s - k*ro, cx + ro, cy + 0.5*s, cx + ro, cy + 2.5*s, cx + ri, cy + 2.5*s, cx + ri, cy + 0.5*s,
            cx + ri, cy + 0.5*s - k*ri, cx + k*ri, cy + 0.5*s - ri, cx, cy + 0.5*s - ri, cx - k*ri, cy + 0.5*s - ri, cx - ri, cy + 0.5*s - k*ri, cx - ri, cy + 0.5*s, cx - ri, cy + 2.5*s,
            cx - 0.6*s, cy + 1.8*s, cx + 2.8*s, cy - 2.2*s, cx + 3.6*s, cy - 1.4*s, cx + 0.6*s, cy + 2.4*s)
    elseif kind == "loop" or kind == "loop_off" then
        local hw, hh = 5.6*s, 3.6*s
        path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - hw, cy - hh, cx + hw, cy - hh, cx + hw, cy + hh, cx - hw, cy + hh,
            cx - hw + st, cy - hh + st, cx - hw + st, cy + hh - st, cx + hw - st, cy + hh - st, cx + hw - st, cy - hh + st)
        if kind == "loop_off" then path = path .. string.format(" m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx - 6.6*s, cy - 4.4*s, cx - 5.4*s, cy - 5.4*s, cx + 6.6*s, cy + 4.4*s, cx + 5.4*s, cy + 5.4*s) end
    elseif kind == "time" then
        local ro, ri = 5.0*s, 3.7*s
        path = string.format("m %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx, cy - ro, cx + k*ro, cy - ro, cx + ro, cy - k*ro, cx + ro, cy,
            cx + ro, cy + k*ro, cx + k*ro, cy + ro, cx, cy + ro,
            cx - k*ro, cy + ro, cx - ro, cy + k*ro, cx - ro, cy,
            cx - ro, cy - k*ro, cx - k*ro, cy - ro, cx, cy - ro,
            cx, cy - ri, cx - k*ri, cy - ri, cx - ri, cy - k*ri, cx - ri, cy,
            cx - ri, cy + k*ri, cx - k*ri, cy + ri, cx, cy + ri,
            cx + k*ri, cy + ri, cx + ri, cy + k*ri, cx + ri, cy,
            cx + ri, cy - k*ri, cx + k*ri, cy - ri, cx, cy - ri,
            cx - 0.6*s, cy - 2.8*s, cx + 0.6*s, cy - 2.8*s, cx + 0.6*s, cy + 0.5*s, cx - 0.6*s, cy + 0.5*s,
            cx - 0.4*s, cy - 0.5*s, cx + 2.4*s, cy - 0.5*s, cx + 2.4*s, cy + 0.6*s, cx - 0.4*s, cy + 0.6*s)
    elseif kind == "play" then
        path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f c",
            cx - 3.4*s, cy - 4.8*s, cx + 4.8*s, cy, cx - 3.4*s, cy + 4.8*s)
    elseif kind == "pause" then
        path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - 4.2*s, cy - 4.6*s, cx - 1.3*s, cy - 4.6*s, cx - 1.3*s, cy + 4.6*s, cx - 4.2*s, cy + 4.6*s,
            cx + 1.3*s, cy - 4.6*s, cx + 4.2*s, cy - 4.6*s, cx + 4.2*s, cy + 4.6*s, cx + 1.3*s, cy + 4.6*s)
    end
    if path == "" then return "" end
    return string.format([[{\an7\pos(0,0)\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s{\p0}]], alpha_hex, path)
end
local function infer_pill_icon(lbl)
    local l = tostring(lbl or ""):lower()
    local is_off = l:find("off", 1, true) ~= nil
    if l == "muted" then return "mute"
    elseif l:find("volume", 1, true) then
        local pct = tonumber(l:match("(%d+)%%")) or 50
        if pct <= 0 then return "mute"
        elseif pct <= 33 then return "vol_low"
        elseif pct <= 66 then return "vol_med"
        else return "vol_high" end
    elseif l == "unmuted" then return "vol_high"
    elseif l:find("subtitle", 1, true) then return is_off and "sub_off" or "sub"
    elseif l:find("audio", 1, true) then return "aud"
    elseif l:find("speed", 1, true) then return "speed"
    elseif l:find("loop", 1, true) then return is_off and "loop_off" or "loop"
    elseif l:find(" / ", 1, true) then return "time"
    elseif l == "paused" then return "pause"
    elseif l == "playing" then return "play" end
    return nil
end
local function draw_pill(x, y, w, h, opacity, label, fs, icon_kind, align_mode, accent_col)
    local op = clamp(opacity, 0, 1); if op <= 0.005 then return "" end
    local sc = h / 38.0
    local ik = icon_kind or infer_pill_icon(label)
    local units = 0
    for ch in tostring(label or ""):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        if ch:match("^[il1%.%:%/%s]$") or ch == "\194\183" then units = units + 0.30
        elseif ch:match("^[MWODQGU]$") then units = units + 0.65
        elseif ch:match("^[A-Z0-9%%]$") then units = units + 0.54
        else units = units + 0.46 end
    end
    local txt_w = units * fs
    local pad_x = 15 * sc
    local ico_span = ik and (19 * sc) or 0
    local pw = math.max(ik and (72 * sc) or (62 * sc), pad_x * 2 + ico_span + txt_w)
    local px = (align_mode == "left") and x or ((align_mode == "right") and (x + w - pw) or (x + (w - pw) * 0.5))
    local fa = string.format("%02X", math.floor(255*(1-(1-0x54/255)*op)+0.5))
    local ra = string.format("%02X", math.floor(255*(1-(1-0xA8/255)*op)+0.5))
    local ta = string.format("%02X", math.floor(255*(1-0.94*op)+0.5))
    local ring_c = accent_col or mat_c.bord
    local bg = string.format([[{\an7\pos(%.2f,%.2f)\p1\bord%.2f\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]], px, y, math.max(1.1, h*0.032), ring_c, ra, mat_c.bg, fa, stadium_path(pw, h))
    if ik then
        local content_w = ico_span + txt_w
        local start_x = px + (pw - content_w) * 0.5
        local ico = draw_pill_icon(ik, start_x + 6 * sc, y + h * 0.5, sc, ta)
        local vol_n = tonumber(tostring(label):match("mpv volume.-(%d+)%%"))
        local is_boost = (vol_n ~= nil and vol_n > 100)
        if is_boost then ico = ico:gsub("FFFFFF", "0000FF") end
        local disp_lbl = esc_ass(label)
        if ik == "time" then
            local c_t, t_t = tostring(label):match("^(.-)(%s*/%s*.*)$")
            if c_t and t_t then
                disp_lbl = "{\b800}" .. esc_ass(c_t) .. "{\b300\1c&HB0B0B0&}" .. esc_ass(t_t)
            end
        end
        local txt = string.format([[{\an4\pos(%.2f,%.2f)\fn%s\fs%d\b1\bord0\shad0\1c&H%s&\1a&H%s&}%s]], start_x + ico_span, y + h * 0.5, TEXT_FONT, fs, is_boost and "0000FF" or "FFFFFF", ta, disp_lbl)
        return bg .. "\n" .. ico .. "\n" .. txt
    end
    return bg .. "\n" .. string.format([[{\an5\pos(%.2f,%.2f)\fn%s\fs%d\b1\bord0\shad0\1c&H%s&\1a&H%s&}%s]], px + pw * 0.5, y + h * 0.5, TEXT_FONT, fs, accent_col or "FFFFFF", ta, esc_ass(label))
end
local LIST_FADE_IN, LIST_NUDGE_DUR = 0.16, 0.18
local function get_list_op(st, now)
    if not st then return 0 end
    local elapsed = now - st.start
    if elapsed >= LIST_HOLD + LIST_FADE then return 0 end
    local fi = st.skip_fi and 1.0 or lerp(st.start_op or 0, 1.0, ease_in_out(clamp(elapsed / LIST_FADE_IN, 0, 1)))
    return fi * (1.0 - ease_in_out(clamp((elapsed - LIST_HOLD) / LIST_FADE, 0, 1)))
end
local function get_list_y(st, now)
    if not st then return 0 end
    local nt = clamp((now - st.start) / LIST_NUDGE_DUR, 0, 1)
    if nt >= 1 then return 0 end
    local rem = 1 - nt
    if st.is_toggle then
        return (st.nudge_from or 0) * (rem * rem * rem) - 11.0 * math.sin(nt * math.pi * 2) * (rem * rem)
    end
    return -14.0 * (rem * rem * rem)
end
local function draw_track_list_card(w, h, scale, now, st)
    local elapsed = now - st.start
    if elapsed >= LIST_HOLD + LIST_FADE then return nil end
    local op = get_list_op(st, now)
    if op <= 0.005 then return "" end
    local rows, max_vis, total = st.rows, 9, #st.rows
    local first_i, last_i = 1, total
    if total > max_vis then
        first_i = clamp((st.active_idx or 1) - 4, 1, total - max_vis + 1)
        last_i = first_i + max_vis - 1
    end
    local hdr_h, row_h, pad_x, pad_y = 30 * scale, 22 * scale, 16 * scale, 10 * scale
    local card_w = math.min(w * 0.78, 430 * scale)
    local card_h = hdr_h + (last_i - first_i + 1) * row_h + pad_y * 1.4
    local cx, cy = (w - card_w) * 0.5, 22 * scale + get_list_y(st, now) * scale
    local fa = string.format("%02X", math.floor(255 * (1.0 - (1.0 - 0x36 / 255.0) * op) + 0.5))
    local ra = string.format("%02X", math.floor(255 * (1.0 - (1.0 - 0x98 / 255.0) * op) + 0.5))
    local out = { string.format([[{\an7\pos(%.2f,%.2f)\p1\bord1.2\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]], cx, cy, mat_c.bord, ra, mat_c.bg, fa, rounded_rect_path(card_w, card_h, 14 * scale)) }
    local h_ico = st.header:find("Subtitle", 1, true) and "sub" or "aud"
    local ha = string.format("%02X", math.floor(255 * (1.0 - 0.96 * op) + 0.5))
    out[#out + 1] = draw_pill_icon(h_ico, cx + pad_x + 6 * scale, cy + pad_y + hdr_h * 0.42, scale * 0.95, ha)
    out[#out + 1] = string.format([[{\an4\pos(%.2f,%.2f)\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]], cx + pad_x + 19 * scale, cy + pad_y + hdr_h * 0.42, TEXT_FONT, math.floor(12.5 * scale + 0.5), ha, esc_ass(st.header))
    out[#out + 1] = string.format([[{\an6\pos(%.2f,%.2f)\fn%s\fs%d\b0\bord0\shad0\1c&HD4D4D4&\1a&H%s&}%s]], cx + card_w - pad_x, cy + pad_y + hdr_h * 0.42, TEXT_FONT, math.floor(11.0 * scale + 0.5), string.format("%02X", math.floor(255 * (1.0 - 0.55 * op) + 0.5)), esc_ass(st.counter))
    local y_cur, row_fs, meta_fs = cy + pad_y + hdr_h, math.floor(11.8 * scale + 0.5), math.floor(10.2 * scale + 0.5)
    for idx = first_i, last_i do
        local r, ry = rows[idx], y_cur + row_h * 0.5
        if r.active then out[#out + 1] = string.format([[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s{\p0}]], cx + 8 * scale, y_cur + 1 * scale, string.format("%02X", math.floor(255 * (1.0 - 0.16 * op) + 0.5)), rounded_rect_path(card_w - 16 * scale, row_h - 2 * scale, 7 * scale)) end
        local dr = 3.2 * scale; local dx = cx + pad_x + dr
        out[#out + 1] = string.format([[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s{\p0}]], dx - dr, ry - dr, string.format("%02X", math.floor(255 * (1.0 - (r.active and 0.98 or 0.30) * op) + 0.5)), stadium_path(dr * 2, dr * 2))
        local lbl = (#r.label > 38) and (r.label:sub(1, 36) .. "...") or r.label
        out[#out + 1] = string.format([[{\an4\pos(%.2f,%.2f)\fn%s\fs%d\%s\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]], dx + dr + 8 * scale, ry, TEXT_FONT, row_fs, r.active and "b1" or "b0", string.format("%02X", math.floor(255 * (1.0 - (r.active and 0.98 or 0.62) * op) + 0.5)), esc_ass(lbl))
        if r.meta and r.meta ~= "" then out[#out + 1] = string.format([[{\an6\pos(%.2f,%.2f)\fn%s\fs%d\b1\bord0\shad0\1c&HD4D4D4&\1a&H%s&}%s]], cx + card_w - pad_x, ry, TEXT_FONT, meta_fs, string.format("%02X", math.floor(255 * (1.0 - (r.active and 0.80 or 0.45) * op) + 0.5)), esc_ass(r.meta)) end
        y_cur = y_cur + row_h
    end
    return table.concat(out, "\n")
end
local function render()
    if not seek_state and not status_state and not list_state then if ui.data ~= "" then ui.data = ""; ui:update() end; return end
    local w, h = mp.get_osd_size(); if not w or not h or w <= 0 or h <= 0 then return end
    local scale, now, parts = get_scale(w, h), mp.get_time(), {}
    if seek_state then
        local el = now - seek_state.start
        if el >= STATUS_HOLD + STATUS_FADE then seek_state = nil else
            local fi = seek_state.skip_fi and 1.0 or ease_out(clamp(el / 0.28, 0, 1))
            local op = fi * (1.0 - ease_in_out(clamp((el - STATUS_HOLD) / STATUS_FADE, 0, 1)))
            local txt = (seek_state.dir > 0 and "+" or "-") .. tostring(math.abs(seek_state.total)) .. "s"
            local ph, pw = 42 * scale, math.max(76, #txt * 9.5 + 34) * scale
            parts[#parts + 1] = draw_pill((seek_state.dir > 0) and (w - 54 * scale - pw) or (54 * scale), (h - ph) * 0.5, pw, ph, op, txt, math.floor(15 * scale + 0.5), nil, (seek_state.dir > 0) and "right" or "left")
        end
    end
    if list_state then local card = draw_track_list_card(w, h, scale, now, list_state); if not card then list_state = nil else parts[#parts + 1] = card end
    elseif status_state then
        local el = now - status_state.start
        if el >= STATUS_HOLD + STATUS_FADE then status_state = nil else
            local fi = status_state.skip_fi and 1.0 or ease_out(clamp(el / 0.28, 0, 1)); local op = fi * (1.0 - ease_in_out(clamp((el - STATUS_HOLD) / STATUS_FADE, 0, 1)))
            local txt, ph = status_state.text, 38 * scale; local pw = math.max(96, #txt * 7.2 + 32) * scale
            parts[#parts + 1] = draw_pill((w - pw) * 0.5, 22 * scale, pw, ph, op, txt, math.floor(13 * scale + 0.5), nil, nil, status_state.col)
        end
    end
    local nd = table.concat(parts, "\n")
    if nd ~= ui.data or ui.res_x ~= w or ui.res_y ~= h then ui.res_x, ui.res_y, ui.data = w, h, nd; ui:update() end
end
local anim_timer = nil
local function ensure_anim()
    if anim_timer then return end
    anim_timer = mp.add_periodic_timer(1 / 144, function()
        render()
        if not seek_state and not status_state and not list_state then
            anim_timer:kill()
            anim_timer = nil
        end
    end)
end
local function show_status_pill(text, force, col, sync_now)
    if (not initialized and not force) or not text or text == "" then return end
    local now = sync_now or mp.get_time()
    local keep_fi = (status_state and (now - status_state.start) < STATUS_HOLD) or false
    status_state = { text = text, start = now, skip_fi = keep_fi, col = (col and col ~= "") and col or nil }; render(); ensure_anim()
end
local function show_track_list_pill(kind)
    if not initialized or mp.get_property_bool("user-data/menu-open", false) then return end
    local now = mp.get_time()
    local cur_op = get_list_op(list_state, now)
    local is_toggle = cur_op > 0.02
    local keep_fi = cur_op >= 0.995
    local cur_y = is_toggle and clamp(get_list_y(list_state, now), -14, 6) or 0
    local rows, active_idx = {}, 1
    if kind == "sub" then
        local cur_sid, vis = tostring(mp.get_property("sid", "no")), mp.get_property_bool("sub-visibility", true)
        local is_off = (cur_sid == "no" or cur_sid == "false" or not vis)
        rows[#rows + 1] = { label = "Off", meta = "", active = is_off }
        local n = 0
        for _, tr in ipairs(mp.get_property_native("track-list") or {}) do
            if tr.type == "sub" then
                n = n + 1
                local act = (not is_off and tostring(tr.id) == cur_sid)
                local title = (tr.title or ""):gsub("%s*%b()$", "")
                if title == "" then title = (tr.lang or ("Track " .. tostring(tr.id))) end
                local meta = ((tr.lang or ""):upper() .. " " .. (tr.codec or ""):upper()):gsub("^%s+", ""):gsub("%s+$", "")
                rows[#rows + 1] = { label = string.format("(%d) %s", n, title), meta = meta, active = act }
                if act then active_idx = #rows end
            end
        end
        list_state = { header = "Available Subtitle Tracks", counter = is_off and "Off" or string.format("%d / %d", active_idx - 1, n), rows = rows, active_idx = active_idx, start = now, start_op = cur_op, skip_fi = keep_fi, is_toggle = is_toggle, nudge_from = cur_y }
    else
        local cur_aid, muted = tostring(mp.get_property("aid", "no")), mp.get_property_bool("mute", false)
        local is_off = (cur_aid == "no" or cur_aid == "false" or muted)
        rows[#rows + 1] = { label = "Off", meta = "", active = is_off }
        local n = 0
        for _, tr in ipairs(mp.get_property_native("track-list") or {}) do
            if tr.type == "audio" then
                n = n + 1
                local act = (not is_off and tostring(tr.id) == cur_aid)
                local title = (tr.title or ""):gsub("%s*%b()$", "")
                if title == "" then title = (tr.lang or ("Track " .. tostring(tr.id))) end
                local ch = tr["demux-channel-count"] and (tostring(tr["demux-channel-count"]) .. "ch") or ""
                local meta = ((tr.lang or ""):upper() .. " " .. (tr.codec or ""):upper() .. " " .. ch):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
                rows[#rows + 1] = { label = string.format("(%d) %s", n, title), meta = meta, active = act }
                if act then active_idx = #rows end
            end
        end
        if #rows == 0 then rows = { { label = "No audio tracks", meta = "", active = true } } end
        list_state = { header = "Available Audio Tracks", counter = is_off and "Off" or string.format("%d / %d", active_idx - 1, n), rows = rows, active_idx = active_idx, start = now, start_op = cur_op, skip_fi = keep_fi, is_toggle = is_toggle, nudge_from = cur_y }
    end
    status_state = nil; render(); ensure_anim()
end
local function show_seek_pill(sec)
    local n = tonumber(sec) or 0; if n == 0 then return end
    local dir, now = (n > 0) and 1 or -1, mp.get_time()
    if seek_state and seek_state.dir == dir and (now - seek_state.start) < 0.42 then seek_state.total = seek_state.total + math.abs(n); seek_state.start = now; seek_state.skip_fi = true
    else seek_state = { dir = dir, total = math.abs(n), start = now, skip_fi = false } end
    local dur = mp.get_property_number("duration", 0) or 0
    if dur > 0 then local pos = clamp((mp.get_property_number("time-pos", 0) or 0) + n, 0, dur); list_state = nil; show_status_pill(fmt_ts(pos) .. " / " .. fmt_ts(dur), true, nil, now) end
    render(); ensure_anim()
end
mp.register_script_message("osd-seek-pill", show_seek_pill)
mp.register_script_message("osd-status-pill", function(t, c) list_state = nil; show_status_pill(t, true, c) end)
mp.observe_property("volume", "number", function(_, v) if v ~= nil then list_state = nil; show_status_pill("mpv volume  \194\183  " .. tostring(math.floor(v + 0.5)) .. "%") end end)
mp.observe_property("mute", "bool", function(_, m) if m ~= nil then list_state = nil; show_status_pill(m and "Muted" or "Unmuted") end end)
mp.observe_property("speed", "number", function(_, s) if s ~= nil then list_state = nil; show_status_pill(string.format("Speed  \194\183  %.2gx", s):gsub("%.00x", "x")) end end)
mp.observe_property("sid", "string", function() show_track_list_pill("sub") end)
mp.observe_property("sub-visibility", "bool", function(_, v) if v ~= nil then list_state = nil; show_status_pill(v and "Subtitles  \194\183  On" or "Subtitles  \194\183  Off") end end)
mp.observe_property("aid", "string", function() show_track_list_pill("audio") end)
mp.observe_property("loop-file", "string", function(_, l) if l ~= nil then list_state = nil; show_status_pill(l == "inf" and "Loop File  \194\183  On" or "Loop File  \194\183  Off") end end)
mp.observe_property("pause", "bool", function(_, p) if p ~= nil then list_state = nil; show_status_pill(p and "Paused" or "Playing") end end)
mp.observe_property("user-data/matugen-theme", "bool", function() sync_mat_hud(true); render() end)
mp.add_periodic_timer(1.5, function() if mp.get_property_bool("user-data/matugen-theme", false) then local oa = mat_c.acc; sync_mat_hud(false); if mat_c.acc ~= oa then render() end end end)
mp.register_event("file-loaded", function() initialized = false; mp.add_timeout(0.25, function() initialized = true end) end)
