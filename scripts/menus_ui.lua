local mp = require "mp"
local utils = require "mp.utils"

local ANIM_DURATION = 0.18
local HOVER_DURATION = 0.09
local FRAME_INTERVAL = 1 / 144
local TEXT_FONT = "Inter"

local DRAWER_WIDTH = 370
local ROW_HEIGHT = 48
local TALL_ROW_HEIGHT = 70
local ROW_GAP = 5

local cached_sys_fonts = nil
local function get_system_fonts()
    if cached_sys_fonts then return cached_sys_fonts end
    local res = utils.subprocess({ args = { "fc-list", ":", "family" }, cancellable = false })
    local seen, list = {}, {}
    if res and res.status == 0 and res.stdout then
        for line in res.stdout:gmatch("[^\r\n]+") do
            local fam = line:match("^([^,]+)")
            if fam then
                fam = fam:gsub("^%s+", ""):gsub("%s+$", "")
                if fam ~= "" and not seen[fam] then
                    seen[fam] = true
                    list[#list + 1] = fam
                end
            end
        end
    end
    if #list == 0 then
        list = { "Inter", "Sans", "Noto Sans", "Roboto", "DejaVu Sans", "Liberation Sans" }
    else
        table.sort(list, function(a, b) return a:lower() < b:lower() end)
    end
    cached_sys_fonts = list
    return list
end

local fav_fonts = {}
local function toggle_fav_font(fam)
    if not fam or fam == "" then return end
    fav_fonts[fam] = not fav_fonts[fam] or nil
end

local function get_sub_fonts_items()
    local cur = mp.get_property("sub-font", "Inter") or "Inter"
    local favs, rest = {}, {}
    for _, fam in ipairs(get_system_fonts()) do
        if fav_fonts[fam] then favs[#favs + 1] = fam else rest[#rest + 1] = fam end
    end
    local items = {}
    for idx, fam in ipairs(favs) do
        local is_sel = (fam == cur)
        items[#items + 1] = {
            id = "sub_font_set",
            font_name = fam,
            is_fav = true,
            divider = (idx == #favs and #rest > 0),
            icon = is_sel and "check" or "",
            label = fam,
            value = "",
            selected = is_sel,
        }
    end
    for _, fam in ipairs(rest) do
        local is_sel = (fam == cur)
        items[#items + 1] = {
            id = "sub_font_set",
            font_name = fam,
            is_fav = false,
            icon = is_sel and "check" or "",
            label = fam,
            value = "",
            selected = is_sel,
        }
    end
    return items
end
local SUB_COLORS = {
    { name = "White",  ass = "#FFFFFF", hex = "FFFFFF" },
    { name = "Yellow", ass = "#FFE600", hex = "00E6FF" },
    { name = "Cyan",   ass = "#00E5FF", hex = "FFE500" },
    { name = "Green",  ass = "#4ADE80", hex = "80DE4A" },
}

local ui = mp.create_osd_overlay("ass-events")
ui.z = 20

local is_open, hw_guide_open, sh_guide_open, aud_guide_open = false, false, false, false
mp.set_property_bool("user-data/menu-open", false)

local anim_t = 0.0
local anim_timer, hover_timer = nil, nil
local last_anim_tick, last_hover_tick = nil, nil

local current_page = "root"
local drawer_expanded = false
local cached_items = {}
local input_mode = "keyboard"
local hovered_row = nil
local hovered_pill = 1
local hover_close, logo_surge_t, logo_quote_idx = 0.0, -10.0, 0
local logo_hold_start, logo_charged, logo_hamon_t = nil, false, -10.0
local about_upd_state = "idle"
local OVERDRIVE_VER = "V1.1.0-HotSnow"
local OVERDRIVE_URL = "https://github.com/rayyan-404/mpv-overdrive"
local LOGO_QUOTES = {
    { "SUNLIGHT YELLOW OVERDRIVE!!!", "0AD6FF", "0066AA" },
    { "HAMON OVERDRIVE!!!",           "18B8FF", "005599" },
    { "SCARLET OVERDRIVE!!!",         "1E2BFF", "000A88" },
    { "TURQUOISE BLUE OVERDRIVE!!!",  "FFDC1A", "886600" },
    { "OVERDRIVE BARRAGE!!!",        "FF45B5", "771055" },
}
local function lerp_bgr(c1, c2, u)
    u = math.max(0, math.min(1, u))
    local b1, g1, r1 = tonumber(c1:sub(1,2),16), tonumber(c1:sub(3,4),16), tonumber(c1:sub(5,6),16)
    local b2, g2, r2 = tonumber(c2:sub(1,2),16), tonumber(c2:sub(3,4),16), tonumber(c2:sub(5,6),16)
    return string.format("%02X%02X%02X", math.floor(b1+(b2-b1)*u+0.5), math.floor(g1+(g2-g1)*u+0.5), math.floor(r1+(r2-r1)*u+0.5))
end
local hl_y, hl_h = nil, nil
local hl_alpha = 0.0
local hp_row, hp_pill, hp_hdr = {}, {}, {}
local function get_hp(tbl, key)
    return tbl[key] or 0.0
end
local function step_hp(tbl, active_key, dt, speed)
    local changed = false
    local k = 1.0 - math.exp(-dt * speed)
    for id, val in pairs(tbl) do
        local tgt = (id == active_key) and 1.0 or 0.0
        local nv = val + (tgt - val) * k
        if math.abs(nv - tgt) < 0.005 then
            nv = tgt
        else
            changed = true
        end
        if nv <= 0.005 and tgt == 0.0 then
            tbl[id] = nil
        else
            tbl[id] = nv
        end
    end
    if active_key ~= nil and tbl[active_key] == nil then
        tbl[active_key] = 0.001
        changed = true
    end
    return changed
end
local scroll_y = 0.0
local target_scroll_y = 0.0
local key_bound = false

-- cache for row layout: avoids recomputing rects for the whole item list
-- (can be 100s of entries, e.g. the font list) on every single render/anim frame
local rect_cache_items, rect_cache_scale = nil, nil
local rect_cache_rects, rect_cache_total_h = nil, 0

local matugen_enabled = false
local matugen_file = mp.command_native({ "expand-path", "~/.config/matugen/generated/mpv.json" })
local matugen_mtime = 0
local MAT_DEFAULT = { bg = "101010", bord = "D4D4D4", acc = "FFFFFF", acc_txt = "0B0B0B", txt = "FFFFFF", sub_txt = "D4D4D4" }
local mat_pal = { bg = "101010", bord = "D4D4D4", acc = "FFFFFF", acc_txt = "0B0B0B", txt = "FFFFFF", sub_txt = "D4D4D4" }

local function hex_to_bgr(hex, fallback)
    local h = tostring(hex or ""):gsub("^#", "")
    if #h ~= 6 or not h:match("^[0-9a-fA-F]+$") then return fallback end
    return (h:sub(5,6) .. h:sub(3,4) .. h:sub(1,2)):upper()
end

local function refresh_matugen_palette(force)
    mp.set_property_bool("user-data/matugen-theme", matugen_enabled)
    if not matugen_enabled then
        mat_pal = MAT_DEFAULT
        return
    end
    local info = utils.file_info(matugen_file)
    if not info then return end
    if not force and info.mtime == matugen_mtime then return end
    local f = io.open(matugen_file, "r")
    if not f then return end
    local d = utils.parse_json(f:read("*a") or "{}")
    f:close()
    if type(d) == "table" then
        matugen_mtime = info.mtime or 0
        mp.set_property_bool("user-data/matugen-theme", true)
        mat_pal = {
            bg      = hex_to_bgr(d.background, "1E201F"),
            bord    = hex_to_bgr(d.window_border, "414944"),
            acc     = hex_to_bgr(d.foreground, "A1D1BB"),
            acc_txt = hex_to_bgr(d.foreground_text, "053829"),
            txt     = hex_to_bgr(d.background_text, "E2E3E0"),
            sub_txt = hex_to_bgr(d.heatmap or d.background_text, "B8CBC1"),
        }
    end
end

local settings_file = mp.command_native({ "expand-path", "~~/menus_settings.json" })
local ss_jump_sec = 5
local PERSIST_KEYS = {
    "sub-font", "sub-bold", "sub-font-size", "sub-pos", "sub-color",
    "sub-border-style", "sub-border-size", "sub-shadow-offset", "sub-shadow-color", "sub-back-color",
    "audio-channels", "af",
    "keepaspect", "panscan", "video-aspect-override",
    "screenshot-directory",
}

local function save_persistent_settings()
    local data = {}
    for _, k in ipairs(PERSIST_KEYS) do
        local v = mp.get_property_native(k)
        if v ~= nil then data[k] = v end
    end
    data["__ss_jump_sec"] = ss_jump_sec
    data["__matugen_theme"] = matugen_enabled
    local fl = {}; for k, v in pairs(fav_fonts) do if v then fl[#fl + 1] = k end end; table.sort(fl); data["__fav_fonts"] = fl
    local f = io.open(settings_file, "w")
    if f then
        f:write(utils.format_json(data) or "{}")
        f:close()
    end
end

local function load_persistent_settings()
do
    local f = io.open(settings_file, "r")
    if f then
        local d = utils.parse_json(f:read("*a") or "{}")
        f:close()
        if type(d) == "table" and type(d["__ss_jump_sec"]) == "number" then
            ss_jump_sec = math.max(1, math.floor(d["__ss_jump_sec"]))
        end
        if type(d) == "table" and type(d["__matugen_theme"]) == "boolean" then
            matugen_enabled = d["__matugen_theme"]
            refresh_matugen_palette(true)
        end
        if type(d) == "table" and type(d["__fav_fonts"]) == "table" then
            fav_fonts = {}; for _, fn in ipairs(d["__fav_fonts"]) do if type(fn) == "string" and fn ~= "" then fav_fonts[fn] = true end end
        end
    end
end
mp.set_property("screenshot-format", "png")
mp.set_property("screenshot-template", "%F-%P")
    local f = io.open(settings_file, "r")
    if not f then return end
    local raw = f:read("*a")
    f:close()
    local data = utils.parse_json(raw or "{}")
    if type(data) ~= "table" then return end
    for _, k in ipairs(PERSIST_KEYS) do
        if data[k] ~= nil then
            if k == "af" and type(data[k]) == "table" then
                local clean = {}
                for _, flt in ipairs(data[k]) do
                    if flt.name ~= "loudnorm" and flt.label ~= "loudnorm" then
                        clean[#clean + 1] = flt
                    end
                end
                data[k] = clean
            end
            pcall(function() mp.set_property_native(k, data[k]) end)
        end
    end
end

load_persistent_settings()

local render

-- ==========================================
-- HELPERS & VECTOR SHAPES
-- ==========================================

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
local function lerp(a, b, t) return a + (b - a) * t end
local function ease_out(t) local u = 1 - clamp(t, 0, 1); return 1 - u * u * u end
local function get_scale(w, h) return clamp(math.min(w / 1280, h / 720), 0.70, 1.45) * 1.15 end

local function scale_alpha(hex_alpha, mult)
    local base_a = tonumber(hex_alpha or "00", 16) or 0
    local opacity = (1.0 - base_a / 255.0) * (mult or 1.0)
    return string.format("%02X", math.floor(255 * (1.0 - clamp(opacity, 0.0, 1.0)) + 0.5))
end

local path_cache = {}
local function rounded_rect_path(w, h, r)
    local key = string.format("%.1f_%.1f_%.1f", w, h, r)
    local cached = path_cache[key]
    if cached then return cached end
    r = math.min(r, w * 0.5, h * 0.5)
    local k = 0.5522848 * r
    local res = table.concat({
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
    path_cache[key] = res
    return res
end

local function stadium_path(w, h)
    return rounded_rect_path(w, h, h * 0.5)
end

local cw_cache = {}
local function rounded_rect_cw(x1, y1, x2, y2, r)
    local key = string.format("%.1f_%.1f_%.1f_%.1f_%.1f", x1, y1, x2, y2, r)
    if cw_cache[key] then return cw_cache[key] end
    local k = 0.5522848 * r
    local res_c = table.concat({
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
    cw_cache[key] = res_c
    return res_c
end

local ccw_cache = {}
local function rounded_rect_ccw(x1, y1, x2, y2, r)
    local key = string.format("%.1f_%.1f_%.1f_%.1f_%.1f", x1, y1, x2, y2, r)
    if ccw_cache[key] then return ccw_cache[key] end
    local k = 0.5522848 * r
    local res_ccw = table.concat({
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
    ccw_cache[key] = res_ccw
    return res_ccw
end

local function escape_ass(str)
    local lb, rb, bs = string.char(123), string.char(125), string.char(92)
    return tostring(str or ""):gsub(lb, bs .. lb):gsub(rb, bs .. rb)
end

local PUI = {}
function PUI.lerp_alpha(a1, a2, u)
    u = clamp(u, 0, 1)
    local v1 = tonumber(a1 or "00", 16) or 0
    local v2 = tonumber(a2 or "00", 16) or 0
    return string.format("%02X", math.floor(v1 + (v2 - v1) * u + 0.5))
end

function PUI.draw_pill_glow(x, y, w, h, ht, color_hex, row_p, clip_tag, is_strong)
    if ht <= 0.01 then return nil end
    local glow_a = PUI.lerp_alpha("FF", is_strong and "62" or "A4", ht)
    return string.format(
        [[{\an7\pos(%.2f,%.2f)%s\p1\bord1.8\blur2.4\shad0\3c&H%s&\3a&H%s&\1a&HFF&}%s{\p0}]],
        x, y, clip_tag or "", color_hex, scale_alpha(glow_a, row_p), stadium_path(w, h)
    )
end

function PUI.pill_hover_style(ht, is_active, is_kb)
    ht = clamp(ht or 0, 0, 1)
    if is_active then
        local fill_c = lerp_bgr(mat_pal.acc, "FFFFFF", ht * 0.28)
        local fill_a = PUI.lerp_alpha("16", "04", ht)
        local bord_c = lerp_bgr(is_kb and "FFFFFF" or "D4D4D4", "FFFFFF", ht)
        local bord_a = PUI.lerp_alpha("28", "00", ht)
        local bord_w = lerp(1.1, is_kb and 1.85 or 1.55, ht)
        return fill_c, fill_a, bord_c, bord_a, bord_w, mat_pal.acc_txt
    end
    local tgt_fill = is_kb and "484848" or "585858"
    local tgt_fa   = is_kb and "36" or "30"
    local tgt_ba   = is_kb and "00" or "18"
    local tgt_bw   = is_kb and 1.85 or 1.55
    return lerp_bgr("1C1C1C", tgt_fill, ht),
           PUI.lerp_alpha("48", tgt_fa, ht),
           lerp_bgr("D4D4D4", "FFFFFF", ht),
           PUI.lerp_alpha("95", tgt_ba, ht),
           lerp(1.1, tgt_bw, ht),
           mat_pal.txt
end

function PUI.append_segmented_switch(parts, sr, ht, sw_on, labels, is_kb, pill_fs, scale, row_p, clip_tag)
    local g = PUI.draw_pill_glow(sr.x, sr.y, sr.w, sr.h, ht, "FFFFFF", row_p, clip_tag, is_kb)
    if g then parts[#parts + 1] = g end
    local fill_c, fill_a, bord_c, bord_a, bord_w = PUI.pill_hover_style(ht, false, is_kb)
    parts[#parts + 1] = string.format(
        [[{\an7\pos(%.2f,%.2f)%s\p1\bord%.2f\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]],
        sr.x, sr.y, clip_tag, bord_w, bord_c, scale_alpha(bord_a, row_p), fill_c, scale_alpha(fill_a, row_p), stadium_path(sr.w, sr.h)
    )
    local half_w = sr.w * 0.5
    local pad = 2 * scale
    local thumb_x = sr.x + (sw_on and half_w or 0)
    local thumb_c = sw_on and lerp_bgr(mat_pal.acc, "FFFFFF", ht * 0.28) or "FFFFFF"
    local thumb_a = sw_on and PUI.lerp_alpha("10", "04", ht) or PUI.lerp_alpha("B4", "96", ht)
    parts[#parts + 1] = string.format(
        [[{\an7\pos(%.2f,%.2f)%s\p1\bord0\shad0\1c&H%s&\1a&H%s&}%s{\p0}]],
        thumb_x + pad, sr.y + pad, clip_tag, thumb_c, scale_alpha(thumb_a, row_p), stadium_path(half_w - pad * 2, sr.h - pad * 2)
    )
    parts[#parts + 1] = string.format(
        [[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&H%s&\1a&H%s&}%s]],
        sr.x + half_w * 0.5, sr.y + sr.h * 0.5, clip_tag, TEXT_FONT, pill_fs,
        sw_on and "D4D4D4" or "FFFFFF", scale_alpha(sw_on and PUI.lerp_alpha("78", "50", ht) or "08", row_p), escape_ass(labels[1])
    )
    parts[#parts + 1] = string.format(
        [[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&H%s&\1a&H%s&}%s]],
        sr.x + half_w * 1.5, sr.y + sr.h * 0.5, clip_tag, TEXT_FONT, pill_fs,
        sw_on and mat_pal.acc_txt or "D4D4D4", scale_alpha(sw_on and "00" or PUI.lerp_alpha("78", "50", ht), row_p), escape_ass(labels[2])
    )
end

-- ==========================================
-- PURE-VECTOR MENU ICONS (\p1)
-- ==========================================

local function vec_icon(path_str, alpha_hex, mult, clip_tag)
    return string.format(
        [[{\an7\pos(0,0)%s\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s{\p0}]],
        clip_tag or "", scale_alpha(alpha_hex or "00", mult), path_str
    )
end

local function draw_row_icon(id, cx, cy, s, alpha_hex, mult, clip_tag)
    if type(id)=="string" and id:sub(1,6)=="badge:" then local lbl=id:sub(7); local hw=(#lbl>=4 and 11.4 or 10.4)*s; local hh,st,cr=7.0*s,1.3*s,3.2*s; local o=rounded_rect_cw(cx-hw,cy-hh,cx+hw,cy+hh,cr); local i=rounded_rect_ccw(cx-hw+st,cy-hh+st,cx+hw-st,cy+hh-st,math.max(0.6,cr-st*0.7)); local fs=math.max(6,math.floor((#lbl>=4 and 7.1 or 8.2)*s+0.5)); return vec_icon(o.." "..i,alpha_hex,mult,clip_tag).."\n"..string.format([[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],cx,cy,clip_tag or "",TEXT_FONT,fs,scale_alpha(alpha_hex,mult),lbl) end
    local st = 1.4 * s
    if id == "subtitles" then
        local hw, hh, cr = 6.4 * s, 5.2 * s, 2.0 * s
        local o = rounded_rect_cw(cx - hw, cy - hh, cx + hw, cy + hh, cr)
        local i = rounded_rect_ccw(cx - hw + st, cy - hh + st, cx + hw - st, cy + hh - st, 0.7 * s)
        local l1 = rounded_rect_cw(cx - 3.2 * s, cy + 0.4 * s, cx + 3.2 * s, cy + 1.6 * s, 0.5 * s)
        local l2 = rounded_rect_cw(cx - 3.2 * s, cy + 2.4 * s, cx + 1.8 * s, cy + 3.6 * s, 0.5 * s)
        return vec_icon(table.concat({ o, i, l1, l2 }, " "), alpha_hex, mult, clip_tag)
    elseif id == "audio" then
        local r_out, r_in = 5.8 * s, 4.3 * s
        local k = 0.5522848
        local ay = cy - 0.3 * s
        local band = string.format(
            "m %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f l %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f c",
            cx - r_out, ay + 1.6 * s, cx - r_out, ay,
            cx - r_out, ay - k * r_out, cx - k * r_out, ay - r_out, cx, ay - r_out,
            cx + k * r_out, ay - r_out, cx + r_out, ay - k * r_out, cx + r_out, ay,
            cx + r_out, ay + 1.6 * s, cx + r_in, ay + 1.6 * s, cx + r_in, ay,
            cx + r_in, ay - k * r_in, cx + k * r_in, ay - r_in, cx, ay - r_in,
            cx - k * r_in, ay - r_in, cx - r_in, ay - k * r_in, cx - r_in, ay,
            cx - r_in, ay + 1.6 * s
        )
        local c1 = rounded_rect_cw(cx - r_out, ay + 0.5 * s, cx - r_out + 2.2 * s, ay + 5.2 * s, 1.0 * s)
        local c2 = rounded_rect_cw(cx + r_out - 2.2 * s, ay + 0.5 * s, cx + r_out, ay + 5.2 * s, 1.0 * s)
        return vec_icon(band .. " " .. c1 .. " " .. c2, alpha_hex, mult, clip_tag)
    elseif id == "video" then
        local hw, hh, cr = 6.4 * s, 5.2 * s, 1.8 * s
        local o = rounded_rect_cw(cx - hw, cy - hh, cx + hw, cy + hh, cr)
        local i = rounded_rect_ccw(cx - hw + st, cy - hh + st, cx + hw - st, cy + hh - st, 0.7 * s)
        local tri = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f c", cx - 1.6 * s, cy - 2.4 * s, cx + 2.6 * s, cy, cx - 1.6 * s, cy + 2.4 * s)
        return vec_icon(table.concat({ o, i, tri }, " "), alpha_hex, mult, clip_tag)
    elseif id == "playlist" then
        local b1 = rounded_rect_cw(cx - 6.0 * s, cy - 4.0 * s, cx + 6.0 * s, cy - 2.6 * s, 0.6 * s)
        local b2 = rounded_rect_cw(cx - 6.0 * s, cy - 0.7 * s, cx + 6.0 * s, cy + 0.7 * s, 0.6 * s)
        local b3 = rounded_rect_cw(cx - 6.0 * s, cy + 2.6 * s, cx + 1.0 * s, cy + 4.0 * s, 0.6 * s)
        local tri = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f c", cx + 2.5 * s, cy + 1.2 * s, cx + 6.2 * s, cy + 3.3 * s, cx + 2.5 * s, cy + 5.4 * s)
        return vec_icon(table.concat({ b1, b2, b3, tri }, " "), alpha_hex, mult, clip_tag)
    elseif id == "chapters" then
        local hw, hh, cr = 6.6 * s, 5.2 * s, 1.6 * s
        local l_out = rounded_rect_cw(cx - hw, cy - hh, cx + st * 0.45, cy + hh, cr)
        local l_in  = rounded_rect_ccw(cx - hw + st, cy - hh + st, cx - st * 0.45, cy + hh - st, math.max(0.5, cr * 0.45))
        local r_out = rounded_rect_cw(cx - st * 0.45, cy - hh, cx + hw, cy + hh, cr)
        local r_in  = rounded_rect_ccw(cx + st * 0.45, cy - hh + st, cx + hw - st, cy + hh - st, math.max(0.5, cr * 0.45))
        local lh, lr = 0.55 * s, 0.45 * s
        local line1 = rounded_rect_cw(cx + 1.8 * s, cy - 1.5 * s - lh, cx + 4.4 * s, cy - 1.5 * s + lh, lr)
        local line2 = rounded_rect_cw(cx + 1.8 * s, cy + 1.5 * s - lh, cx + 4.4 * s, cy + 1.5 * s + lh, lr)
        return vec_icon(table.concat({ l_out, l_in, r_out, r_in, line1, line2 }, " "), alpha_hex, mult, clip_tag)
    elseif id == "navigation" then
        local hw, hh, cr = 6.4 * s, 5.0 * s, 1.8 * s
        local o = rounded_rect_cw(cx - hw, cy - hh, cx + hw, cy + hh, cr)
        local i = rounded_rect_ccw(cx - hw + st, cy - hh + st, cx + hw - st, cy + hh - st, 0.7 * s)
        local arr = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx - 2.5 * s, cy + 2.5 * s, cx + 0.5 * s, cy - 2.5 * s, cx + 2.5 * s, cy + 2.5 * s, cx, cy + 1.2 * s)
        return vec_icon(table.concat({ o, i, arr }, " "), alpha_hex, mult, clip_tag)
    elseif id == "tools" then
        local r_tip, r_root, r_in = 6.2 * s, 4.5 * s, 2.4 * s
        local n, step = 8, math.pi * 0.25
        local hw_r, hw_t = 0.19, 0.125
        local pts = {}
        for i = 0, n - 1 do
            local a = i * step
            local a1, a2, a3, a4, a5 = a - hw_r, a - hw_t, a + hw_t, a + hw_r, a + step * 0.5
            pts[#pts + 1] = string.format("%s %.2f %.2f", (i == 0) and "m" or "l", cx + r_root * math.cos(a1), cy + r_root * math.sin(a1))
            pts[#pts + 1] = string.format("l %.2f %.2f", cx + r_tip * math.cos(a2), cy + r_tip * math.sin(a2))
            pts[#pts + 1] = string.format("l %.2f %.2f", cx + r_tip * math.cos(a3), cy + r_tip * math.sin(a3))
            pts[#pts + 1] = string.format("l %.2f %.2f", cx + r_root * math.cos(a4), cy + r_root * math.sin(a4))
            pts[#pts + 1] = string.format("l %.2f %.2f", cx + r_root * math.cos(a5), cy + r_root * math.sin(a5))
        end
        local gear = table.concat(pts, " ") .. " c"
        local hole = rounded_rect_ccw(cx - r_in, cy - r_in, cx + r_in, cy + r_in, r_in)
        return vec_icon(gear .. " " .. hole, alpha_hex, mult, clip_tag)
    elseif id == "bookmarks" then
        local w, h = 4.6 * s, 6.0 * s
        local outer = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f c", cx - w, cy - h, cx + w, cy - h, cx + w, cy + h, cx, cy + 2.4 * s, cx - w, cy + h)
local inner = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f c", cx - w + st, cy - h + st, cx - w + st, cy + h - st * 1.6, cx, cy + 2.4 * s - st * 1.2, cx + w - st, cy + h - st * 1.6, cx + w - st, cy - h + st)
return vec_icon(outer .. " " .. inner, alpha_hex, mult, clip_tag)
elseif id == "aspect" then
    local hw, hh, cr = 6.6 * s, 4.8 * s, 1.5 * s
    local o = rounded_rect_cw(cx-hw, cy-hh, cx+hw, cy+hh, cr)
    local i = rounded_rect_ccw(cx-hw+st, cy-hh+st, cx+hw-st, cy+hh-st, 0.5*s)
    local c1 = rounded_rect_cw(cx-4.2*s, cy-2.6*s, cx-1.4*s, cy-1.5*s, 0.4*s) .. " " .. rounded_rect_cw(cx-4.2*s, cy-2.6*s, cx-3.1*s, cy-0.4*s, 0.4*s)
    local c2 = rounded_rect_cw(cx+1.4*s, cy+1.5*s, cx+4.2*s, cy+2.6*s, 0.4*s) .. " " .. rounded_rect_cw(cx+3.1*s, cy+0.4*s, cx+4.2*s, cy+2.6*s, 0.4*s)
    return vec_icon(table.concat({ o, i, c1, c2 }, " "), alpha_hex, mult, clip_tag)
elseif id == "zoom" then
    local ox, oy, ro, ri = cx - 1.2 * s, cy - 1.2 * s, 4.6 * s, 3.3 * s
    local o = rounded_rect_cw(ox-ro, oy-ro, ox+ro, oy+ro, ro)
    local i = rounded_rect_ccw(ox-ri, oy-ri, ox+ri, oy+ri, ri)
    local p1 = rounded_rect_cw(ox-1.8*s, oy-0.55*s, ox+1.8*s, oy+0.55*s, 0.4*s)
    local p2 = rounded_rect_cw(ox-0.55*s, oy-1.8*s, ox+0.55*s, oy+1.8*s, 0.4*s)
    local hdl = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", ox+2.5*s, oy+3.4*s, cx+5.8*s, cy+5.8*s, cx+4.8*s, cy+6.7*s, ox+1.6*s, oy+4.2*s)
    return vec_icon(table.concat({ o, i, p1, p2, hdl }, " "), alpha_hex, mult, clip_tag)
elseif id == "chip" then
    local hw = 4.4 * s
    local o = rounded_rect_cw(cx-hw, cy-hw, cx+hw, cy+hw, 1.3*s)
    local i = rounded_rect_ccw(cx-hw+st, cy-hw+st, cx+hw-st, cy+hw-st, 0.5*s)
    local c = rounded_rect_cw(cx-1.6*s, cy-1.6*s, cx+1.6*s, cy+1.6*s, 0.5*s)
    local pins = {
        rounded_rect_cw(cx-6.4*s, cy-2.4*s, cx-4.4*s, cy-1.2*s, 0.4*s),
        rounded_rect_cw(cx-6.4*s, cy+1.2*s, cx-4.4*s, cy+2.4*s, 0.4*s),
        rounded_rect_cw(cx+4.4*s, cy-2.4*s, cx+6.4*s, cy-1.2*s, 0.4*s),
        rounded_rect_cw(cx+4.4*s, cy+1.2*s, cx+6.4*s, cy+2.4*s, 0.4*s),
        rounded_rect_cw(cx-2.4*s, cy-6.4*s, cx-1.2*s, cy-4.4*s, 0.4*s),
        rounded_rect_cw(cx+1.2*s, cy-6.4*s, cx+2.4*s, cy-4.4*s, 0.4*s),
        rounded_rect_cw(cx-2.4*s, cy+4.4*s, cx-1.2*s, cy+6.4*s, 0.4*s),
        rounded_rect_cw(cx+1.2*s, cy+4.4*s, cx+2.4*s, cy+6.4*s, 0.4*s),
    }
    return vec_icon(table.concat({ o, i, c, table.concat(pins, " ") }, " "), alpha_hex, mult, clip_tag)
elseif id == "gpu" then
    local hw, hh = 6.6 * s, 4.4 * s
    local o = rounded_rect_cw(cx-hw, cy-hh, cx+hw, cy+hh, 1.4*s)
    local i = rounded_rect_ccw(cx-hw+st, cy-hh+st, cx+hw-st, cy+hh-st, 0.5*s)
    local f1o = rounded_rect_cw(cx-4.5*s, cy-2.2*s, cx-0.5*s, cy+1.8*s, 2.0*s)
    local f1i = rounded_rect_ccw(cx-3.3*s, cy-1.0*s, cx-1.7*s, cy+0.6*s, 0.8*s)
    local f2o = rounded_rect_cw(cx+0.7*s, cy-2.2*s, cx+4.7*s, cy+1.8*s, 2.0*s)
    local f2i = rounded_rect_ccw(cx+1.9*s, cy-1.0*s, cx+3.5*s, cy+0.6*s, 0.8*s)
    return vec_icon(table.concat({ o, i, f1o, f1i, f2o, f2i }, " "), alpha_hex, mult, clip_tag)
elseif id == "shaders" then
    local s1 = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f c",
        cx-1.2*s, cy-6.2*s, cx+0.3*s, cy-1.5*s, cx+4.8*s, cy, cx+0.3*s, cy+1.5*s,
        cx-1.2*s, cy+6.2*s, cx-2.7*s, cy+1.5*s, cx-6.8*s, cy, cx-2.7*s, cy-1.5*s)
    local s2 = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
        cx+4.2*s, cy-5.6*s, cx+5.2*s, cy-3.6*s, cx+4.2*s, cy-1.6*s, cx+3.2*s, cy-3.6*s)
    return vec_icon(s1 .. " " .. s2, alpha_hex, mult, clip_tag)
elseif id == "rotate" then
    local ro, ri = 5.4 * s, 3.9 * s
    local o = rounded_rect_cw(cx-ro, cy-ro, cx+ro, cy+ro, ro)
    local i = rounded_rect_ccw(cx-ri, cy-ri, cx+ri, cy+ri, ri)
    local arr = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f c", cx+2.4*s, cy-6.4*s, cx+6.6*s, cy-3.2*s, cx+2.2*s, cy-2.0*s)
    return vec_icon(table.concat({ o, i, arr }, " "), alpha_hex, mult, clip_tag)
elseif id == "stream" then
    local c = rounded_rect_cw(cx-1.4*s, cy-1.4*s, cx+1.4*s, cy+1.4*s, 1.4*s)
    local b1 = rounded_rect_cw(cx-4.2*s, cy-3.2*s, cx-2.9*s, cy+3.2*s, 0.6*s)
    local b2 = rounded_rect_cw(cx+2.9*s, cy-3.2*s, cx+4.2*s, cy+3.2*s, 0.6*s)
    local b3 = rounded_rect_cw(cx-6.6*s, cy-5.0*s, cx-5.3*s, cy+5.0*s, 0.6*s)
    local b4 = rounded_rect_cw(cx+5.3*s, cy-5.0*s, cx+6.6*s, cy+5.0*s, 0.6*s)
    return vec_icon(table.concat({ c, b1, b2, b3, b4 }, " "), alpha_hex, mult, clip_tag)
elseif id == "file_open" then
    local hw, hh, cr = 6.2 * s, 4.6 * s, 1.5 * s
    local o = rounded_rect_cw(cx - hw, cy - hh + 0.6 * s, cx + hw, cy + hh + 0.6 * s, cr)
    local i = rounded_rect_ccw(cx - hw + st, cy - hh + 0.6 * s + st, cx + hw - st, cy + hh + 0.6 * s - st, 0.6 * s)
    local tab = rounded_rect_cw(cx - hw, cy - hh - 1.2 * s, cx - 0.6 * s, cy - hh + 1.2 * s, 0.8 * s)
    return vec_icon(table.concat({ o, i, tab }, " "), alpha_hex, mult, clip_tag)
elseif id == "repeat" then
    local hw, hh, cr = 6.2 * s, 4.2 * s, 2.0 * s
    local o = rounded_rect_cw(cx - hw, cy - hh, cx + hw, cy + hh, cr)
    local i = rounded_rect_ccw(cx - hw + st, cy - hh + st, cx + hw - st, cy + hh - st, 0.8 * s)
    return vec_icon(o .. " " .. i, alpha_hex, mult, clip_tag)
elseif id == "trash" then
    local lid = rounded_rect_cw(cx - 5.6 * s, cy - 4.4 * s, cx + 5.6 * s, cy - 3.1 * s, 0.6 * s)
    local hdl = rounded_rect_cw(cx - 2.2 * s, cy - 5.8 * s, cx + 2.2 * s, cy - 4.2 * s, 0.6 * s)
    local o = rounded_rect_cw(cx - 4.4 * s, cy - 2.6 * s, cx + 4.4 * s, cy + 5.6 * s, 1.2 * s)
    local i = rounded_rect_ccw(cx - 4.4 * s + st, cy - 2.6 * s + st, cx + 4.4 * s - st, cy + 5.6 * s - st, 0.5 * s)
    return vec_icon(table.concat({ lid, hdl, o, i }, " "), alpha_hex, mult, clip_tag)
elseif id == "power" then
    local ro, ri = 5.4 * s, 4.0 * s
    local o = rounded_rect_cw(cx - ro, cy - ro, cx + ro, cy + ro, ro)
    local i = rounded_rect_ccw(cx - ri, cy - ri, cx + ri, cy + ri, ri)
    local bar = rounded_rect_cw(cx - 0.7 * s, cy - 6.2 * s, cx + 0.7 * s, cy + 0.4 * s, 0.5 * s)
    return vec_icon(table.concat({ o, i, bar }, " "), alpha_hex, mult, clip_tag)
elseif id == "camera" then
    local hw, hh, cr = 6.4 * s, 4.6 * s, 1.6 * s
    local o = rounded_rect_cw(cx - hw, cy - hh + 0.8 * s, cx + hw, cy + hh + 0.8 * s, cr)
    local i = rounded_rect_ccw(cx - hw + st, cy - hh + 0.8 * s + st, cx + hw - st, cy + hh + 0.8 * s - st, 0.6 * s)
    local bump = rounded_rect_cw(cx - 2.4 * s, cy - hh - 1.0 * s, cx + 2.4 * s, cy - hh + 1.0 * s, 0.6 * s)
    local lo = rounded_rect_cw(cx - 2.2 * s, cy - 1.4 * s, cx + 2.2 * s, cy + 3.0 * s, 2.2 * s)
    local li = rounded_rect_ccw(cx - 1.0 * s, cy - 0.2 * s, cx + 1.0 * s, cy + 1.8 * s, 1.0 * s)
    return vec_icon(table.concat({ o, i, bump, lo, li }, " "), alpha_hex, mult, clip_tag)
elseif id == "keyboard" then
    local hw, hh, cr = 6.6 * s, 4.4 * s, 1.4 * s
    local o = rounded_rect_cw(cx - hw, cy - hh, cx + hw, cy + hh, cr)
    local i = rounded_rect_ccw(cx - hw + st, cy - hh + st, cx + hw - st, cy + hh - st, 0.5 * s)
    local k1 = rounded_rect_cw(cx - 4.0 * s, cy - 1.8 * s, cx - 2.2 * s, cy - 0.4 * s, 0.3 * s)
    local k2 = rounded_rect_cw(cx - 0.9 * s, cy - 1.8 * s, cx + 0.9 * s, cy - 0.4 * s, 0.3 * s)
    local k3 = rounded_rect_cw(cx + 2.2 * s, cy - 1.8 * s, cx + 4.0 * s, cy - 0.4 * s, 0.3 * s)
    local sp = rounded_rect_cw(cx - 3.2 * s, cy + 0.8 * s, cx + 3.2 * s, cy + 2.1 * s, 0.4 * s)
    return vec_icon(table.concat({ o, i, k1, k2, k3, sp }, " "), alpha_hex, mult, clip_tag)
elseif id == "font" then
    local l1 = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx - 0.7 * s, cy - 5.4 * s, cx + 0.7 * s, cy - 5.4 * s, cx - 3.6 * s, cy + 5.2 * s, cx - 5.1 * s, cy + 5.2 * s)
    local l2 = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx - 0.7 * s, cy - 5.4 * s, cx + 0.7 * s, cy - 5.4 * s, cx + 5.1 * s, cy + 5.2 * s, cx + 3.6 * s, cy + 5.2 * s)
    local bar = rounded_rect_cw(cx - 2.6 * s, cy + 1.0 * s, cx + 2.6 * s, cy + 2.3 * s, 0.4 * s)
    return vec_icon(table.concat({ l1, l2, bar }, " "), alpha_hex, mult, clip_tag)
elseif id == "bold" then
    local o = rounded_rect_cw(cx - 4.8 * s, cy - 5.2 * s, cx + 4.8 * s, cy + 5.2 * s, 1.6 * s)
    local i = rounded_rect_ccw(cx - 4.8 * s + st, cy - 5.2 * s + st, cx + 4.8 * s - st, cy + 5.2 * s - st, 0.6 * s)
    local b1 = rounded_rect_cw(cx - 2.2 * s, cy - 3.0 * s, cx + 1.8 * s, cy - 0.4 * s, 0.7 * s)
    local b2 = rounded_rect_cw(cx - 2.2 * s, cy + 0.4 * s, cx + 2.4 * s, cy + 3.0 * s, 0.7 * s)
    return vec_icon(table.concat({ o, i, b1, b2 }, " "), alpha_hex, mult, clip_tag)
elseif id == "text_size" then
    local t1 = rounded_rect_cw(cx - 5.8 * s, cy - 4.8 * s, cx + 0.8 * s, cy - 3.4 * s, 0.4 * s)
    local s1 = rounded_rect_cw(cx - 3.2 * s, cy - 4.8 * s, cx - 1.8 * s, cy + 4.8 * s, 0.4 * s)
    local t2 = rounded_rect_cw(cx + 0.4 * s, cy - 1.2 * s, cx + 5.8 * s, cy + 0.1 * s, 0.4 * s)
    local s2 = rounded_rect_cw(cx + 2.4 * s, cy - 1.2 * s, cx + 3.8 * s, cy + 4.8 * s, 0.4 * s)
    return vec_icon(table.concat({ t1, s1, t2, s2 }, " "), alpha_hex, mult, clip_tag)
elseif id == "pos_y" then
    local hw, hh, cr = 6.2 * s, 5.0 * s, 1.6 * s
    local o = rounded_rect_cw(cx - hw, cy - hh, cx + hw, cy + hh, cr)
    local i = rounded_rect_ccw(cx - hw + st, cy - hh + st, cx + hw - st, cy + hh - st, 0.6 * s)
    local bar = rounded_rect_cw(cx - 3.6 * s, cy + 1.4 * s, cx + 3.6 * s, cy + 2.8 * s, 0.5 * s)
    return vec_icon(table.concat({ o, i, bar }, " "), alpha_hex, mult, clip_tag)
elseif id == "palette" then
    local ro, ri = 5.6 * s, 4.1 * s
    local o = rounded_rect_cw(cx - ro, cy - ro, cx + ro, cy + ro, ro)
    local i = rounded_rect_ccw(cx - ri, cy - ri, cx + ri, cy + ri, ri)
    local d1 = rounded_rect_cw(cx - 2.4 * s, cy - 2.2 * s, cx - 0.8 * s, cy - 0.6 * s, 0.8 * s)
    local d2 = rounded_rect_cw(cx + 0.8 * s, cy - 2.2 * s, cx + 2.4 * s, cy - 0.6 * s, 0.8 * s)
    local d3 = rounded_rect_cw(cx - 0.8 * s, cy + 0.8 * s, cx + 0.8 * s, cy + 2.4 * s, 0.8 * s)
    return vec_icon(table.concat({ o, i, d1, d2, d3 }, " "), alpha_hex, mult, clip_tag)
elseif id == "edge_style" then
    local b1 = rounded_rect_cw(cx - 5.4 * s, cy - 5.0 * s, cx + 2.6 * s, cy + 3.0 * s, 1.3 * s)
    local b1i = rounded_rect_ccw(cx - 5.4 * s + st, cy - 5.0 * s + st, cx + 2.6 * s - st, cy + 3.0 * s - st, 0.5 * s)
    local b2 = rounded_rect_cw(cx - 1.6 * s, cy - 1.6 * s, cx + 5.4 * s, cy + 5.0 * s, 1.3 * s)
    return vec_icon(table.concat({ b1, b1i, b2 }, " "), alpha_hex, mult, clip_tag)
elseif id == "edge_str" then
    local b1 = rounded_rect_cw(cx - 6.0 * s, cy - 2.8 * s, cx + 6.0 * s, cy - 1.5 * s, 0.5 * s)
    local k1 = rounded_rect_cw(cx - 1.0 * s, cy - 4.0 * s, cx + 1.8 * s, cy - 0.3 * s, 1.4 * s)
    local b2 = rounded_rect_cw(cx - 6.0 * s, cy + 1.8 * s, cx + 6.0 * s, cy + 3.1 * s, 0.5 * s)
    local k2 = rounded_rect_cw(cx - 4.2 * s, cy + 0.6 * s, cx - 1.4 * s, cy + 4.3 * s, 1.4 * s)
    return vec_icon(table.concat({ b1, k1, b2, k2 }, " "), alpha_hex, mult, clip_tag)
elseif id == "bg_box" then
    local hw, hh, cr = 6.2 * s, 4.6 * s, 1.6 * s
    local o = rounded_rect_cw(cx - hw, cy - hh, cx + hw, cy + hh, cr)
    local i = rounded_rect_ccw(cx - hw + st, cy - hh + st, cx + hw - st, cy + hh - st, 0.6 * s)
    local fill = rounded_rect_cw(cx - 3.6 * s, cy - 2.0 * s, cx + 3.6 * s, cy + 2.0 * s, 0.8 * s)
    return vec_icon(table.concat({ o, i, fill }, " "), alpha_hex, mult, clip_tag)
elseif id == "clock" then
    local ro, ri = 5.6 * s, 4.1 * s
    local o = rounded_rect_cw(cx - ro, cy - ro, cx + ro, cy + ro, ro)
    local i = rounded_rect_ccw(cx - ri, cy - ri, cx + ri, cy + ri, ri)
    local h1 = rounded_rect_cw(cx - 0.65 * s, cy - 3.2 * s, cx + 0.65 * s, cy + 0.6 * s, 0.4 * s)
    local h2 = rounded_rect_cw(cx - 0.4 * s, cy - 0.65 * s, cx + 2.8 * s, cy + 0.65 * s, 0.4 * s)
    return vec_icon(table.concat({ o, i, h1, h2 }, " "), alpha_hex, mult, clip_tag)
elseif id == "eq_bars" then
    local b1 = rounded_rect_cw(cx - 4.8 * s, cy - 1.8 * s, cx - 3.2 * s, cy + 4.8 * s, 0.6 * s)
    local b2 = rounded_rect_cw(cx - 0.8 * s, cy - 4.8 * s, cx + 0.8 * s, cy + 4.8 * s, 0.6 * s)
    local b3 = rounded_rect_cw(cx + 3.2 * s, cy - 0.4 * s, cx + 4.8 * s, cy + 4.8 * s, 0.6 * s)
    return vec_icon(table.concat({ b1, b2, b3 }, " "), alpha_hex, mult, clip_tag)
elseif id == "stereo_ch" then
    local r1 = rounded_rect_cw(cx - 6.0 * s, cy - 3.8 * s, cx + 1.6 * s, cy + 3.8 * s, 3.8 * s)
    local r1i = rounded_rect_ccw(cx - 6.0 * s + st, cy - 3.8 * s + st, cx + 1.6 * s - st, cy + 3.8 * s - st, 2.4 * s)
    local r2 = rounded_rect_cw(cx - 1.6 * s, cy - 3.8 * s, cx + 6.0 * s, cy + 3.8 * s, 3.8 * s)
    local r2i = rounded_rect_ccw(cx - 1.6 * s + st, cy - 3.8 * s + st, cx + 6.0 * s - st, cy + 3.8 * s - st, 2.4 * s)
    return vec_icon(table.concat({ r1, r1i, r2, r2i }, " "), alpha_hex, mult, clip_tag)
elseif id == "compress" then
    local l1 = rounded_rect_cw(cx - 5.6 * s, cy - 3.8 * s, cx + 5.6 * s, cy - 2.5 * s, 0.5 * s)
    local l2 = rounded_rect_cw(cx - 5.6 * s, cy + 2.5 * s, cx + 5.6 * s, cy + 3.8 * s, 0.5 * s)
    local m1 = rounded_rect_cw(cx - 3.0 * s, cy - 1.2 * s, cx - 1.4 * s, cy + 1.2 * s, 0.5 * s)
    local m2 = rounded_rect_cw(cx + 1.4 * s, cy - 1.2 * s, cx + 3.0 * s, cy + 1.2 * s, 0.5 * s)
    return vec_icon(table.concat({ l1, l2, m1, m2 }, " "), alpha_hex, mult, clip_tag)
elseif id == "check" then
local p1 = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f c",
cx - 5.2 * s, cy + 0.2 * s, cx - 1.6 * s, cy + 3.8 * s, cx + 5.6 * s, cy - 3.6 * s,
cx + 4.4 * s, cy - 4.8 * s, cx - 1.6 * s, cy + 1.4 * s, cx - 4.0 * s, cy - 1.0 * s)
return vec_icon(p1, alpha_hex, mult, clip_tag)
elseif id == "info_circle" then
    local ro, ri = 5.6 * s, 4.2 * s
    local o = rounded_rect_cw(cx - ro, cy - ro, cx + ro, cy + ro, ro)
    local i = rounded_rect_ccw(cx - ri, cy - ri, cx + ri, cy + ri, ri)
    local dot = rounded_rect_cw(cx - 0.75 * s, cy - 3.1 * s, cx + 0.75 * s, cy - 1.6 * s, 0.75 * s)
    local stem = rounded_rect_cw(cx - 0.75 * s, cy - 0.6 * s, cx + 0.75 * s, cy + 3.2 * s, 0.55 * s)
    return vec_icon(table.concat({ o, i, dot, stem }, " "), alpha_hex, mult, clip_tag)
elseif id == "matugen_wand" then
    local wand = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
        cx - 5.4*s, cy + 4.2*s, cx + 1.8*s, cy - 3.0*s, cx + 3.0*s, cy - 1.8*s, cx - 4.2*s, cy + 5.4*s)
    local star = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f c",
        cx + 3.4*s, cy - 6.2*s, cx + 4.1*s, cy - 4.1*s, cx + 6.2*s, cy - 3.4*s, cx + 4.1*s, cy - 2.7*s,
        cx + 3.4*s, cy - 0.6*s, cx + 2.7*s, cy - 2.7*s, cx + 0.6*s, cy - 3.4*s, cx + 2.7*s, cy - 4.1*s)
    local d1 = rounded_rect_cw(cx - 4.6*s, cy - 3.6*s, cx - 3.0*s, cy - 2.0*s, 0.8*s)
    local d2 = rounded_rect_cw(cx + 2.6*s, cy + 2.4*s, cx + 4.2*s, cy + 4.0*s, 0.8*s)
    return vec_icon(table.concat({ wand, star, d1, d2 }, " "), alpha_hex, mult, clip_tag)
elseif id == "file_locate" then
    local hw, hh, cr = 6.2 * s, 4.6 * s, 1.5 * s
    local o = rounded_rect_cw(cx - hw, cy - hh + 0.6 * s, cx + hw, cy + hh + 0.6 * s, cr)
    local i = rounded_rect_ccw(cx - hw + st, cy - hh + 0.6 * s + st, cx + hw - st, cy + hh + 0.6 * s - st, 0.6 * s)
    local tab = rounded_rect_cw(cx - hw, cy - hh - 1.2 * s, cx - 0.6 * s, cy - hh + 1.2 * s, 0.8 * s)
    local arr = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
        cx - 1.8*s, cy + 2.2*s, cx + 2.4*s, cy - 1.4*s, cx + 3.2*s, cy - 0.5*s, cx - 1.0*s, cy + 3.1*s)
    local tip = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f c",
        cx + 0.4*s, cy - 1.6*s, cx + 3.4*s, cy - 1.6*s, cx + 3.4*s, cy + 1.4*s)
    return vec_icon(table.concat({ o, i, tab, arr, tip }, " "), alpha_hex, mult, clip_tag)
elseif id == "cfg_folder" then
    local hw, hh, cr = 6.2 * s, 4.6 * s, 1.5 * s
    local o = rounded_rect_cw(cx - hw, cy - hh + 0.6 * s, cx + hw, cy + hh + 0.6 * s, cr)
    local i = rounded_rect_ccw(cx - hw + st, cy - hh + 0.6 * s + st, cx + hw - st, cy + hh + 0.6 * s - st, 0.6 * s)
    local tab = rounded_rect_cw(cx - hw, cy - hh - 1.2 * s, cx - 0.6 * s, cy - hh + 1.2 * s, 0.8 * s)
    local b1 = rounded_rect_cw(cx - 2.8*s, cy - 0.8*s, cx + 2.8*s, cy + 0.4*s, 0.4*s)
    local b2 = rounded_rect_cw(cx - 2.8*s, cy + 1.4*s, cx + 1.4*s, cy + 2.6*s, 0.4*s)
    return vec_icon(table.concat({ o, i, tab, b1, b2 }, " "), alpha_hex, mult, clip_tag)
elseif id == "folder" then
local hw, hh, cr = 6.2 * s, 4.6 * s, 1.5 * s
local o = rounded_rect_cw(cx - hw, cy - hh + 0.6 * s, cx + hw, cy + hh + 0.6 * s, cr)
local i = rounded_rect_ccw(cx - hw + st, cy - hh + 0.6 * s + st, cx + hw - st, cy + hh + 0.6 * s - st, 0.6 * s)
local tab = rounded_rect_cw(cx - hw, cy - hh - 1.2 * s, cx - 0.6 * s, cy - hh + 1.2 * s, 0.8 * s)
return vec_icon(table.concat({ o, i, tab }, " "), alpha_hex, mult, clip_tag)
end
return ""
end
local function draw_close_x(cx, cy, s, alpha_mult)
local d, t = 5.0 * s, 1.2 * s
local s1 = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx - d + t, cy - d - t, cx + d + t, cy + d - t, cx + d - t, cy + d + t, cx - d - t, cy - d + t)
local s2 = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx + d + t, cy - d + t, cx - d + t, cy + d + t, cx - d - t, cy + d - t, cx + d - t, cy - d - t)
return vec_icon(s1 .. " " .. s2, "00", alpha_mult)
end
local function draw_expand_icon(cx, cy, s, expanded, alpha_mult)
local d, arm, st = 5.2 * s, 3.6 * s, 1.25 * s
local parts = {}
local corners = { { -1, -1 }, { 1, 1 } }
for _, c in ipairs(corners) do
local sx, sy = c[1], c[2]
if expanded then
local vx, vy = cx + sx * (d - arm), cy + sy * (d - arm)
parts[#parts + 1] = rounded_rect_cw(math.min(vx - sx * st * 0.5, vx + sx * arm), vy - st * 0.5, math.max(vx - sx * st * 0.5, vx + sx * arm), vy + st * 0.5, 0.4 * s)
parts[#parts + 1] = rounded_rect_cw(vx - st * 0.5, math.min(vy - sy * st * 0.5, vy + sy * arm), vx + st * 0.5, math.max(vy - sy * st * 0.5, vy + sy * arm), 0.4 * s)
else
local ox, oy = cx + sx * d, cy + sy * d
parts[#parts + 1] = rounded_rect_cw(math.min(ox, ox - sx * arm), math.min(oy, oy - sy * st), math.max(ox, ox - sx * arm), math.max(oy, oy - sy * st), 0.4 * s)
parts[#parts + 1] = rounded_rect_cw(math.min(ox, ox - sx * st), math.min(oy, oy - sy * arm), math.max(ox, ox - sx * st), math.max(oy, oy - sy * arm), 0.4 * s)
end
end
return vec_icon(table.concat(parts, " "), "00", alpha_mult)
end
local function draw_chevron_right(cx, cy, s, alpha_hex, alpha_mult, clip_tag)
local w, h, t = 3.2 * s, 5.2 * s, 1.2 * s
local p1 = string.format(
"m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f c",
cx - w, cy - h, cx + w, cy, cx - w, cy + h,
cx - w - t * 0.7, cy + h - t * 0.7, cx + w - t * 1.4, cy, cx - w - t * 0.7, cy - h + t * 0.7
)
return vec_icon(p1, alpha_hex, alpha_mult, clip_tag)
end
local function draw_heart_icon(cx, cy, s, filled, alpha_hex, alpha_mult, clip_tag)
    local k = 0.5522848
    local r = 2.6 * s
    local lx, rx, ty = cx - r, cx + r, cy - 1.6 * s
    local by = cy + 5.2 * s
    local outer = string.format(
        "m %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f l %.2f %.2f c",
        cx, ty + 0.6*s,
        cx - 0.4*s, ty - r, lx - r, ty - r, lx - r, ty,
        lx - r, ty + r*0.9, cx - 2.6*s, cy + 2.6*s, cx, by,
        cx + 2.6*s, cy + 2.6*s, rx + r, ty + r*0.9, rx + r, ty,
        rx + r, ty - r, cx + 0.4*s, ty - r, cx, ty + 0.6*s,
        cx, ty + 0.6*s, cx, ty + 0.6*s
    )
    if filled then
        return string.format([[{\an7\pos(0,0)%s\p1\bord0\shad0\1c&H3643F4&\1a&H%s&}%s{\p0}]], clip_tag or "", scale_alpha(alpha_hex or "00", alpha_mult), outer)
    end
    return string.format([[{\an7\pos(0,0)%s\p1\bord1.25\shad0\3c&HD4D4D4&\3a&H%s&\1a&HFF&}%s{\p0}]], clip_tag or "", scale_alpha(alpha_hex or "28", alpha_mult), outer)
end

local function draw_chevron_left(cx, cy, s, alpha_hex, alpha_mult)
local w, h, t = 3.2 * s, 5.2 * s, 1.2 * s
local p1 = string.format(
"m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f c",
cx + w, cy - h, cx - w, cy, cx + w, cy + h,
cx + w + t * 0.7, cy + h - t * 0.7, cx - w + t * 1.4, cy, cx + w + t * 0.7, cy - h + t * 0.7
)
return vec_icon(p1, alpha_hex, alpha_mult)
end
-- ==========================================
-- DYNAMIC STATUS & PAGE ITEMS (BRICKS 1-3)
-- ==========================================
local function is_sub_on()
local sid = mp.get_property("sid", "no")
local vis = mp.get_property_bool("sub-visibility", true)
return (sid ~= "no" and sid ~= false and vis)
end
local function is_audio_on()
local aid = mp.get_property("aid", "no")
local muted = mp.get_property_bool("mute", false)
return (aid ~= "no" and aid ~= false and not muted)
end
local function has_af(tag)
local af = mp.get_property_native("af")
if type(af) == "table" then
    for _, f in ipairs(af) do
        if (f.name == tag or f.label == tag) and f.enabled ~= false then return true end
    end
    return false
end
local s = mp.get_property("af", "") or ""
return s:find(tag, 1, true) ~= nil
end
local function remove_af(tag)
local af = mp.get_property_native("af")
if type(af) ~= "table" then return end
local kept = {}
for _, f in ipairs(af) do
    if f.name ~= tag and f.label ~= tag then kept[#kept + 1] = f end
end
mp.set_property_native("af", kept)
end
local function is_stereo_downmix()
return (mp.get_property("audio-channels", "auto-safe") or "auto-safe") == "stereo"
end
local function clean_track_summary(title, lang, fallback)
    local t_clean = (title or ""):gsub("%s*%b()$", ""):gsub("^%s+", ""):gsub("%s+$", "")
    local l_clean = (lang or ""):upper()
    if t_clean ~= "" then return t_clean end
    if l_clean ~= "" then return l_clean end
    return fallback
end
local function get_sub_summary()
    if not is_sub_on() then return "Off" end
    return clean_track_summary(mp.get_property("current-tracks/sub/title"), mp.get_property("current-tracks/sub/lang"), "On")
end
local function get_audio_summary()
    if not is_audio_on() then return "Muted" end
    return clean_track_summary(mp.get_property("current-tracks/audio/title"), mp.get_property("current-tracks/audio/lang"), "On")
end
local function get_playlist_summary()
local p_cnt = mp.get_property_number("playlist-count", 0) or 0
local p_pos = (mp.get_property_number("playlist-pos", 0) or 0) + 1
if p_cnt <= 1 then return "1 item" end
return string.format("%d / %d", p_pos, p_cnt)
end
local function get_chapters_summary()
local c_cnt = mp.get_property_number("chapters", 0) or 0
local c_idx = (mp.get_property_number("chapter", -1) or -1) + 1
if c_cnt <= 0 then return "None" end
return string.format("%d / %d", c_idx, c_cnt)
end
local SUB_MAP={subrip="SRT",srt="SRT",ass="ASS",ssa="SSA",hdmv_pgs_subtitle="PGS",dvd_subtitle="SUB",webvtt="VTT"}
local AUD_MAP={opus="OPUS",aac="AAC",ac3="AC3",eac3="EAC3",dts="DTS",flac="FLAC",mp3="MP3",vorbis="VORB",truehd="THD"}
local function sub_badge(tr) local c=(tr.codec or ""):lower(); if SUB_MAP[c] then return "badge:"..SUB_MAP[c] end; local ext=((tr["external-filename"] or ""):match("%.([^%.]+)$") or ""):upper():gsub("[^A-Z0-9]",""); return ext~="" and ("badge:"..ext:sub(1,4)) or (c~="" and ("badge:"..c:upper():sub(1,4)) or "subtitles") end
local function aud_badge(tr) local c=(tr.codec or ""):lower(); if AUD_MAP[c] then return "badge:"..AUD_MAP[c] end; if c:match("^pcm") then return "badge:PCM" end; return c~="" and ("badge:"..c:upper():sub(1,4)) or "audio" end
local function get_sub_tracks_items()
local items = {
{ id = "sub_load_file", icon = "folder", label = "Load subtitle file…", value = "" },
{ id = "sub_off", icon = (not is_sub_on()) and "check" or "", label = "Off", value = "", selected = not is_sub_on() },
}
local tracks = mp.get_property_native("track-list") or {}
local cur_sid = mp.get_property_number("sid", -1)
local sub_on = is_sub_on()
for _, tr in ipairs(tracks) do
if tr.type == "sub" then
local is_sel = sub_on and (tr.id == cur_sid)
local name = tr.title or tr.lang or ("Track " .. tostring(tr.id))
if tr.title and tr.lang and tr.title ~= tr.lang then
name = string.format("%s (%s)", tr.title, tr.lang)
end
items[#items + 1] = {
id = "sub_select",
sid = tr.id,
icon = sub_badge(tr),
label = name,
value = tr.external and "EXT" or "",
selected = is_sel,
}
end
end
return items
end
local function get_sub_settings_items()
local font = mp.get_property("sub-font", "Inter") or "Inter"
local size = mp.get_property_number("sub-font-size", 42) or 42
local pos = mp.get_property_number("sub-pos", 100) or 100
local delay = mp.get_property_number("sub-delay", 0) or 0
local bold_on = mp.get_property_bool("sub-bold", false)
local bstyle = mp.get_property("sub-border-style", "outline-and-shadow") or "outline-and-shadow"
local bsize = mp.get_property_number("sub-border-size", 2.0) or 2.0
local soff = mp.get_property_number("sub-shadow-offset", 0) or 0
local bg_on = (bstyle == "opaque-box")
local edge_lbl = (soff > 0.2) and "Shadow" or ((bsize > 0.2 and not bg_on) and "Outline" or "None")
local str_val = (edge_lbl == "Shadow") and soff or bsize
local str_lbl = (edge_lbl == "None") and "Disabled" or ((str_val <= 1.8) and "Subtle" or ((str_val >= 3.2) and "Heavy" or "Medium"))
local col = (mp.get_property("sub-color", "#FFFFFF") or "#FFFFFF"):upper():gsub("^#%x%x(%x%x%x%x%x%x)$", "#%1")
local col_name = "Custom"
for _, c in ipairs(SUB_COLORS) do
if col == c.ass then col_name = c.name; break end
end
return {
{ id = "sub_font_page", icon = "font", label = "Font", value = font, has_sub = true },
{ id = "sub_bold", icon = "bold", label = "Bold", switch = { "OFF", "ON" }, switch_right = bold_on, toggle_id = bold_on and "sub_bold_off" or "sub_bold_on" },
{ id = "sub_size", icon = "text_size", label = "Size", value = tostring(math.floor(size)), tall = true, divider = true, pills = {
{ id = "sub_size_down", text = "-2" },
{ id = "sub_size_reset", text = "Reset" },
{ id = "sub_size_up", text = "+2" },
}},
{ id = "sub_pos", icon = "pos_y", label = "Position", value = tostring(math.floor(pos)) .. "%", tall = true, pills = {
{ id = "sub_pos_up", text = "Higher" },
{ id = "sub_pos_reset", text = "Reset" },
{ id = "sub_pos_down", text = "Lower" },
}},
{ id = "sub_color", icon = "palette", label = "Color", value = col_name, tall = true, cols = 2, pills = {
{ id = "sub_col_1", text = "White",  swatch = "FFFFFF", active = (col_name == "White") },
{ id = "sub_col_2", text = "Yellow", swatch = "00E6FF", active = (col_name == "Yellow") },
{ id = "sub_col_3", text = "Cyan",   swatch = "FFE500", active = (col_name == "Cyan") },
{ id = "sub_col_4", text = "Green",  swatch = "80DE4A", active = (col_name == "Green") },
}},
{ id = "sub_edge", icon = "edge_style", label = "Edge", value = edge_lbl, tall = true, pills = {
{ id = "sub_edge_shadow",  text = "Shadow",  active = (edge_lbl == "Shadow") },
{ id = "sub_edge_outline", text = "Outline", active = (edge_lbl == "Outline") },
{ id = "sub_edge_none",    text = "None",    active = (edge_lbl == "None") },
}},
{ id = "sub_edge_str", icon = "edge_str", label = "Edge Strength",
  value = (edge_lbl == "None" or bg_on) and "—" or string.format("%.1f", (edge_lbl == "Shadow") and soff or bsize),
  stepper = true, disabled = (edge_lbl == "None" or bg_on),
  step_down = "sub_edge_down", step_up = "sub_edge_up" },
{ id = "sub_bg", icon = "bg_box", label = "BG Box", switch = { "OFF", "ON" }, switch_right = bg_on, toggle_id = bg_on and "sub_bg_off" or "sub_bg_on", divider = true },
{ id = "sub_delay", icon = "clock", label = "Timing / Delay", value = string.format("%+.1fs", delay), tall = true, pills = {
{ id = "sub_delay_down", text = "-0.1s" },
{ id = "sub_delay_reset", text = "Reset" },
{ id = "sub_delay_up", text = "+0.1s" },
}},
}
end
local function get_aud_tracks_items()
local items = {
{ id = "aud_off", icon = (not is_audio_on()) and "check" or "", label = "Off / Mute", value = "", selected = not is_audio_on() },
}
local tracks = mp.get_property_native("track-list") or {}
local cur_aid = mp.get_property_number("aid", -1)
local aud_on = is_audio_on()
for _, tr in ipairs(tracks) do
if tr.type == "audio" then
local is_sel = aud_on and (tr.id == cur_aid)
local name = tr.title or tr.lang or ("Track " .. tostring(tr.id))
if tr.title and tr.lang and tr.title ~= tr.lang then
name = string.format("%s (%s)", tr.title, tr.lang)
end
local meta = {}
if tr["demux-channel-count"] then meta[#meta + 1] = tostring(tr["demux-channel-count"]) .. "ch" end
if tr.codec then meta[#meta + 1] = tr.codec:upper() end
items[#items + 1] = {
id = "aud_select",
aid = tr.id,
icon = aud_badge(tr),
label = name,
value = tr["demux-channel-count"] and (tostring(tr["demux-channel-count"]).."ch") or "",
selected = is_sel,
}
end
end
return items
end
local function get_aud_settings_items()
local even_on = has_af("dynaudnorm")
local stereo_on = is_stereo_downmix()
local quiet_on = has_af("acompressor")
local delay = mp.get_property_number("audio-delay", 0) or 0
local items = {
{ id = "aud_even", icon = "eq_bars", label = "Even volume", switch = { "OFF", "ON" }, switch_right = even_on, toggle_id = even_on and "aud_even_off" or "aud_even_on" },
{ id = "aud_stereo", icon = "stereo_ch", label = "Downmix to stereo", switch = { "OFF", "ON" }, switch_right = stereo_on, toggle_id = stereo_on and "aud_stereo_off" or "aud_stereo_on" },
{ id = "aud_quiet", icon = "compress", label = "Quiet loud sounds", switch = { "OFF", "ON" }, switch_right = quiet_on, toggle_id = quiet_on and "aud_quiet_off" or "aud_quiet_on" },
{ id = "toggle_aud_guide", custom_h = 24, guide_toggle = true, guide_open = aud_guide_open, label = "Audio guide" },
}
if aud_guide_open then
items[#items + 1] = { id = "noop", custom_h = 111, guide_lines = {
{ "Even volume", "Boosts quiet speech so volume stays more steady." },
{ "Downmix to stereo", "Mixes surround into 2ch for headphones or speakers." },
{ "Quiet loud sounds", "Softens loud peaks & explosions — great at night." },
}}
end
items[#items + 1] = { id = "aud_delay", icon = "clock", label = "Audio Delay", value = string.format("%+.1fs", delay), tall = true, pills = {
{ id = "aud_delay_down", text = "-0.1s" },
{ id = "aud_delay_reset", text = "Reset" },
{ id = "aud_delay_up", text = "+0.1s" },
}}
return items
end
local function format_ts(sec)
    if not sec or sec < 0 then sec = 0 end
    local tot = math.floor(sec + 0.5)
    local h = math.floor(tot / 3600)
    local m = math.floor((tot % 3600) / 60)
    local s = tot % 60
    if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
    return string.format("%02d:%02d", m, s)
end

local function is_stream_url()
    local path = mp.get_property("path", "") or ""
    return path:match("^https?://") ~= nil or path:match("^ytdl://") ~= nil
end

local function get_stream_quality_label()
    if not is_stream_url() then return "Local file" end
    local fmt = mp.get_property("ytdl-format", "") or ""
    local h = fmt:match("height<=(%d+)")
    return h and (h .. "p") or "Auto"
end

local SHADER_ANIME4K = "~~/shaders/Anime4K_Restore_CNN_M.glsl:~~/shaders/Anime4K_Upscale_CNN_x2_M.glsl"
local SHADER_ARTCNN  = "~~/shaders/ArtCNN_C4F32.glsl"
local SHADER_CINEMA  = "~~/shaders/SSimSuperRes.glsl:~~/shaders/KrigBilateral.glsl"

local function get_shader_mode()
    local sh = mp.get_property("glsl-shaders", "") or ""
    if sh == "" then return "OFF" end
    local low = sh:lower()
    if low:find("anime4k", 1, true) then return "Anime4K"
    elseif low:find("artcnn", 1, true) then return "ArtCNN"
    elseif low:find("ssimsuperres", 1, true) or low:find("krig", 1, true) then return "Cinema Clean"
    else return "Custom" end
end

local function get_video_items()
    local hw_cfg = mp.get_property("hwdec", "no") or "no"
    local is_hw = (hw_cfg ~= "no" and hw_cfg ~= "")
    local ar = mp.get_property("video-aspect-override", "-2") or "-2"
    local ar_num = tonumber(ar)
    local ps = mp.get_property_number("panscan", 0) or 0
    local is_stretch = not mp.get_property_bool("keepaspect", true)
    local is_fill = (not is_stretch and ps >= 0.95)
    local is_16_9 = (not is_stretch and not is_fill and (ar == "16:9" or (ar_num and math.abs(ar_num - 16/9) < 0.02)))
    local is_21_9 = (not is_stretch and not is_fill and (ar == "21:9" or (ar_num and math.abs(ar_num - 21/9) < 0.02)))
    local is_4_3  = (not is_stretch and not is_fill and (ar == "4:3"  or (ar_num and math.abs(ar_num - 4/3)  < 0.02)))
    local is_fit  = (not is_stretch and not is_fill and not is_16_9 and not is_21_9 and not is_4_3)
    local ar_lbl = is_stretch and "Stretch" or (is_fill and "Fill" or (is_16_9 and "16:9" or (is_21_9 and "21:9" or (is_4_3 and "4:3" or "Fit to Screen"))))

    local sh_lbl = get_shader_mode()
    local zoom_pct = math.floor((2 ^ (mp.get_property_number("video-zoom", 0) or 0)) * 100 + 0.5)
    local rot = math.floor(mp.get_property_number("video-rotate", 0) or 0)

    local v_list = {
        { id = "vid_dec", icon = "chip", label = "Hardware Decoding", switch = { "SW", "HW" }, switch_right = is_hw, toggle_id = is_hw and "dec_sw" or "dec_hw" },
        { id = "vid_backend", icon = "gpu", label = "HW Backend", value = is_hw and hw_cfg or "Disabled", tall = true, cols = 2, disabled = not is_hw, divider = true, pills = {
            { id = "dec_auto",   text = "Auto",       active = (is_hw and (hw_cfg == "auto-safe" or hw_cfg == "auto")), disabled = not is_hw },
            { id = "dec_vulkan", text = "Vulkan",     active = (is_hw and hw_cfg == "vulkan"),     disabled = not is_hw },
            { id = "dec_vaapi",  text = "VAAPI",      active = (is_hw and hw_cfg == "vaapi"),      disabled = not is_hw },
            { id = "dec_nvdec",  text = "NVDEC-Copy", active = (is_hw and hw_cfg == "nvdec-copy"), disabled = not is_hw },
        }},
        { id = "toggle_hw_guide", custom_h = 24, guide_toggle = true, guide_open = hw_guide_open, label = "Decoder guide" },
        hw_guide_open and { id = "noop", custom_h = 144, guide_lines = {
            { "Auto (auto-safe)", "Safest default — picks the best decoder automatically." },
            { "Vulkan", "Best for AMD/Intel/NVIDIA on Wayland (zero-copy)." },
            { "VAAPI", "Great fallback for AMD/Intel GPUs on Linux." },
            { "NVDEC-Copy", "Best for NVIDIA GPUs when using heavy GLSL shaders." },
        }} or nil,
        { id = "vid_sh", icon = "shaders", label = "GLSL Shaders", value = sh_lbl, tall = true, cols = 2, divider = true, pills = {
            { id = "sh_off",     text = "Off",          active = (sh_lbl == "OFF") },
            { id = "sh_anime4k", text = "Anime4K",      active = (sh_lbl == "Anime4K") },
            { id = "sh_artcnn",  text = "ArtCNN",       active = (sh_lbl == "ArtCNN") },
            { id = "sh_cinema",  text = "Cinema Clean", active = (sh_lbl == "Cinema Clean") },
        }},
        { id = "toggle_sh_guide", custom_h = 24, guide_toggle = true, guide_open = sh_guide_open, label = "Shader guide" },
        sh_guide_open and { id = "noop", custom_h = 144, guide_lines = {
            { "Off", "Native untouched video — best for sharp 4K HDR." },
            { "Anime4K", "Crisp line-art sharpening — best for 720p/1080p anime." },
            { "ArtCNN", "Neural AI upscaling — cleaner, softer anime look." },
            { "Cinema Clean", "Subtle detail & chroma polish for live-action movies." },
        }} or nil,
        { id = "vid_ar", icon = "aspect", label = "Aspect ratio", value = ar_lbl, tall = true, cols = 3, divider = true, pills = {
            { id = "ar_auto",    text = "Fit to Screen", active = is_fit },
            { id = "ar_fit",     text = "Fill",          active = is_fill },
            { id = "ar_stretch", text = "Stretch",       active = is_stretch },
            { id = "ar_16_9",    text = "16:9",          active = is_16_9 },
            { id = "ar_21_9",    text = "21:9",          active = is_21_9 },
            { id = "ar_4_3",     text = "4:3",           active = is_4_3 },
            { id = "ar_reset",   text = "Reset" },
        }},
        { id = "vid_zoom", icon = "zoom", label = "Video Zoom", value = tostring(zoom_pct) .. "%", zoom_slider = true, tall = true },
        { id = "vid_rot", icon = "rotate", label = "Rotate picture", value = tostring(rot) .. "°", tall = true, cols = 2, pills = {
            { id = "rot_ccw", text = "↺" },
            { id = "rot_cw",  text = "↻" },
        }},
    }
    local v_out = {}; for i = 1, 12 do if v_list[i] then v_out[#v_out + 1] = v_list[i] end end
    return v_out
end

local function get_stream_items()
    if not is_stream_url() then
        return {
            { id = "noop", icon = "stream", label = "Playing local file", value = "N/A" },
        }
    end
    local q_lbl = get_stream_quality_label()
    return {
        { id = "vid_qual", icon = "stream", label = "Max Stream Quality", value = q_lbl, tall = true, cols = 2, pills = {
            { id = "qual_auto", text = "Auto",  active = (q_lbl == "Auto") },
            { id = "qual_1080", text = "1080p", active = (q_lbl == "1080p") },
            { id = "qual_720",  text = "720p",  active = (q_lbl == "720p") },
            { id = "qual_480",  text = "480p",  active = (q_lbl == "480p") },
        }},
    }
end

local pl_dir_stack = {}
local AUDIO_EXTS = { mp3 = true, flac = true, wav = true, ogg = true, opus = true, m4a = true, aac = true, wma = true, alac = true, aiff = true, dsf = true, wv = true, mka = true }
local MEDIA_EXTS = { mp4 = true, mkv = true, webm = true, avi = true, mov = true, m4v = true, flv = true, ts = true, wmv = true, mpg = true, mpeg = true, ogv = true, ["3gp"] = true }
for k, v in pairs(AUDIO_EXTS) do MEDIA_EXTS[k] = v end

local function get_media_type_icon(name)
    local ext = (tostring(name or ""):match("%.([^%.]+)$") or ""):upper():gsub("[^A-Z0-9]", "")
    if ext == "" then return "badge:URL" end
    return "badge:" .. ext:sub(1, 4)
end

local function is_local_dir(raw_path)
    if not raw_path or raw_path == "" or raw_path:match("^https?://") or raw_path:match("^ytdl://") or raw_path:match("^edl://") then
        return false, raw_path
    end
    local abs = mp.command_native({ "normalize-path", raw_path }) or raw_path
    local info = utils.file_info(abs)
    return (info ~= nil and info.is_dir == true), abs
end

local function get_playlist_items()
    if #pl_dir_stack > 0 then
        local top = pl_dir_stack[#pl_dir_stack]
        local entries = utils.readdir(top.path, "all") or {}
        local dirs, files = {}, {}
        local cur_path = mp.get_property("path", "") or ""
        local cur_abs = (cur_path ~= "" and not is_stream_url()) and (mp.command_native({ "normalize-path", cur_path }) or cur_path) or cur_path
        for _, name in ipairs(entries) do
            if not name:match("^%.") then
                local full = utils.join_path(top.path, name)
                local info = utils.file_info(full)
                if info and info.is_dir then
                    dirs[#dirs + 1] = { name = name, path = full }
                else
                    local ext = (name:match("%.([^%.]+)$") or ""):lower()
                    if MEDIA_EXTS[ext] then
                        files[#files + 1] = { name = name, path = full }
                    end
                end
            end
        end
        table.sort(dirs, function(a, b) return a.name:lower() < b.name:lower() end)
        table.sort(files, function(a, b) return a.name:lower() < b.name:lower() end)
        local items = {}
        for _, d in ipairs(dirs) do
            items[#items + 1] = {
                id = "pl_open_dir",
                dir_path = d.path,
                dir_title = d.name,
                icon = "folder",
                label = d.name,
                value = "",
                has_sub = true,
            }
        end
        for idx, f in ipairs(files) do
            local is_cur = (cur_abs ~= "" and f.path == cur_abs)
            local clean = f.name:gsub("%.[^%.]+$", "")
            items[#items + 1] = {
                id = "pl_play_file",
                file_path = f.path,
                icon = get_media_type_icon(f.name),
                label = clean,
                value = tostring(idx),
                selected = is_cur,
            }
        end
        if #items == 0 then
            return { { id = "noop", icon = "folder", label = "Folder is empty", value = "" } }
        end
        return items
    end

    local pl = mp.get_property_native("playlist") or {}
    if #pl == 0 then
        return { { id = "noop", label = "Playlist is empty", value = "" } }
    end
    local items = {}
    for i, entry in ipairs(pl) do
        local is_cur = (entry.current == true)
        local is_dir, abs_path = is_local_dir(entry.filename or "")
        local _, fname = utils.split_path(entry.filename or "")
        local title = entry.title
        if not title or title == "" then
            local raw_name = (fname ~= "" and fname or entry.filename or ("Item " .. i))
            title = is_dir and raw_name:gsub("/+$", "") or raw_name:gsub("%.[^%.]+$", "")
        end
        if is_dir then
            items[#items + 1] = {
                id = "pl_open_dir",
                dir_path = abs_path,
                dir_title = title,
                icon = "folder",
                label = title,
                value = tostring(i),
                has_sub = true,
            }
        else
            items[#items + 1] = {
                id = "pl_jump",
                pl_idx = i - 1,
                icon = get_media_type_icon(fname ~= "" and fname or title),
                label = title,
                value = tostring(i),
                selected = is_cur,
            }
        end
    end
    return items
end

local function get_chapters_items()
    local chaps = mp.get_property_native("chapter-list") or {}
    if #chaps == 0 then
        return { { id = "noop", label = "No chapters in this file", value = "" } }
    end
    local cur_ch = mp.get_property_number("chapter", -1)
    local items = {}
    for i, ch in ipairs(chaps) do
        local is_cur = ((i - 1) == cur_ch)
        local title = (ch.title and ch.title ~= "") and ch.title or ("Chapter " .. i)
        items[#items + 1] = {
            id = "chap_jump",
            chap_idx = i - 1,
            icon = is_cur and "check" or "",
            label = title,
            value = format_ts(ch.time or 0),
            selected = is_cur,
        }
    end
    return items
end


local trash_confirm_until = 0

local function open_media_file()
    local cur_path = mp.get_property("path", "") or ""
    local dir = utils.split_path(cur_path)
    mp.command_native_async({
        name = "subprocess",
        playback_only = false,
        capture_stdout = true,
        args = { "zenity", "--file-selection", "--title=Open Media File", "--filename=" .. (dir or ""), "--file-filter=Media | *.mp4 *.mkv *.webm *.avi *.mov *.m4v *.flv *.ts *.mp3 *.flac *.ogg *.wav *.m3u *.m3u8" },
    }, function(success, res)
        if success and res and res.status == 0 and res.stdout then
            local file = res.stdout:gsub("[\r\n]+$", "")
            if file ~= "" then
                mp.commandv("loadfile", file, "replace")
                close_menu()
            end
        end
    end)
end

local function trash_and_nav(mode)
    local path = mp.get_property("path", "") or ""
    if path == "" or is_stream_url() then
        mp.osd_message("Cannot delete a network stream", 1.5)
        return
    end
    local abs = mp.command_native({ "normalize-path", path }) or path
    local _, fname = utils.split_path(abs)
    local p_cnt = mp.get_property_number("playlist-count", 0) or 0
    local p_pos = mp.get_property_number("playlist-pos", 0) or 0

    mp.command_native_async({
        name = "subprocess",
        playback_only = false,
        args = { "sh", "-c", 'gio trash "$1" 2>/dev/null || trash-put "$1"', "_", abs },
    }, function(success, res)
        if success and res and res.status == 0 then
            remove_bookmarks_for_path(abs)
            mp.osd_message("Moved to Trash: " .. (fname or abs), 2.0)
            if mode == "quit" then
                save_persistent_settings()
                mp.commandv("quit")
            elseif p_cnt <= 1 then
                close_menu()
                mp.commandv("stop")
            elseif mode == "prev" then
                local prev_idx = (p_pos > 0) and (p_pos - 1) or (p_cnt - 2)
                mp.commandv("playlist-remove", "current")
                mp.add_timeout(0.05, function()
                    mp.set_property_number("playlist-pos", math.max(0, prev_idx))
                end)
            else
                mp.commandv("playlist-remove", "current")
            end
        else
            mp.osd_message("Trash failed (install glib2 or trash-cli)", 2.0)
        end
    end)
end

local function get_dmenu_items()
    local is_local = (mp.get_property("path", "") ~= "" and not is_stream_url())
    return {
        { id = "dmenu_next", icon = "trash", label = "Delete file & Next", value = "", disabled = not is_local },
        { id = "dmenu_quit", icon = "trash", label = "Delete file & Quit", value = "", disabled = not is_local },
    }
end

local function get_navigation_items()
    local p_cnt = mp.get_property_number("playlist-count", 0) or 0
    local has_multi = (p_cnt > 1)
    local lf = (mp.get_property("loop-file", "no") or "no") ~= "no"
    local lp = (mp.get_property("loop-playlist", "no") or "no") ~= "no"
    local is_local = (mp.get_property("path", "") ~= "" and not is_stream_url())
    local confirming = (mp.get_time() < trash_confirm_until)
    return {
        { id = "nav_open", icon = "file_open", label = "Open File…", value = "" },
        { id = "nav_pl_step", icon = "playlist", label = "Playlist Track", value = get_playlist_summary(), tall = true, cols = 2, disabled = not has_multi, pills = {
            { id = "nav_prev", text = "Prev", disabled = not has_multi },
            { id = "nav_next", text = "Next", disabled = not has_multi },
        }},
        { id = "nav_loop_file", icon = "repeat", label = "Loop Current File", switch = { "OFF", "ON" }, switch_right = lf, toggle_id = lf and "loop_file_off" or "loop_file_on" },
        { id = "nav_loop_pl", icon = "repeat", label = "Loop Playlist", divider = true, switch = { "OFF", "ON" }, switch_right = lp, toggle_id = lp and "loop_pl_off" or "loop_pl_on" },
        { id = "nav_reveal", icon = "folder", label = "Show in File Manager", value = "", divider = true, disabled = not is_local },
        { id = "dmenu", icon = "trash", label = "The DMenu", value = "", has_sub = true },
    }
end

local input_conf_path = mp.command_native({ "expand-path", "~~/input.conf" })

local function get_screenshot_dir()
    local dir = mp.get_property("screenshot-directory", "") or ""
    if dir ~= "" then
        local exp = mp.command_native({ "expand-path", dir })
        if exp and exp ~= "" then return exp end
    end
    local cur = mp.get_property("path", "") or ""
    if cur ~= "" and not is_stream_url() then
        local pdir = utils.split_path(mp.command_native({ "normalize-path", cur }) or cur)
        if pdir and pdir ~= "" then return pdir end
    end
    return mp.command_native({ "expand-path", "~~/" })
end

local function parse_input_conf()
    local list = {}
    local f = io.open(input_conf_path, "r")
    if not f then return list end
    local lnum = 0
    for line in f:lines() do
        lnum = lnum + 1
        local trimmed = line:match("^%s*(.-)%s*$")
        if trimmed ~= "" and not trimmed:match("^#") then
            local no_comment = trimmed:gsub("%s+#.*$", "")
            local key, cmd = no_comment:match("^(%S+)%s+(.+)$")
            if key and cmd then
                list[#list + 1] = { line_num = lnum, key = key, cmd = cmd }
            end
        end
    end
    f:close()
    return list
end

local function edit_keybinding_entry(entry)
    local prompt = entry
        and ("Edit key for: " .. entry.cmd)
        or "Enter new binding (format: KEY command, e.g. F5 screenshot):"
    local def_val = entry and entry.key or ""
    mp.command_native_async({
        name = "subprocess",
        playback_only = false,
        capture_stdout = true,
        args = { "zenity", "--entry", "--title=Key Bindings Editor", "--text=" .. prompt, "--entry-text=" .. def_val },
    }, function(success, res)
        if not success or not res or res.status ~= 0 or not res.stdout then return end
        local val = res.stdout:gsub("[\r\n]+$", ""):match("^%s*(.-)%s*$")
        if val == "" then return end
        if entry then
            local new_key = val:match("^(%S+)")
            if not new_key then return end
            local lines = {}
            local f = io.open(input_conf_path, "r")
            if f then
                for l in f:lines() do lines[#lines + 1] = l end
                f:close()
            end
            if lines[entry.line_num] then
                lines[entry.line_num] = lines[entry.line_num]:gsub("^(%s*)%S+", "%1" .. new_key, 1)
                local fw = io.open(input_conf_path, "w")
                if fw then
                    fw:write(table.concat(lines, "\n") .. "\n")
                    fw:close()
                    mp.commandv("load-input-conf", input_conf_path)
                    mp.osd_message("Updated key: " .. new_key .. " -> " .. entry.cmd, 2.0)
                end
            end
        else
            local f = io.open(input_conf_path, "a")
            if f then
                f:write("\n" .. val .. "\n")
                f:close()
                mp.commandv("load-input-conf", input_conf_path)
                mp.osd_message("Added binding: " .. val, 2.0)
            end
        end
        if is_open and current_page == "keybinds" then
            cached_items = get_page_items("keybinds")
            render()
        end
    end)
end

local function get_keybinds_items()
    local binds = parse_input_conf()
    local items = {
        { id = "kb_open_conf", icon = "file_open", label = "Open input.conf", value = "Edit file" },
        { id = "kb_add", icon = "keyboard", label = "+ Add New Key Binding…", value = tostring(#binds) .. " keys" },
    }
    for _, b in ipairs(binds) do
        items[#items + 1] = {
            id = "kb_edit",
            kb_entry = b,
            icon = "keyboard",
            label = b.cmd,
            value = b.key,
        }
    end
    return items
end

local function choose_screenshot_dir()
    local cur_dir = get_screenshot_dir()
    mp.command_native_async({
        name = "subprocess",
        playback_only = false,
        capture_stdout = true,
        args = { "zenity", "--file-selection", "--directory", "--title=Select Screenshot Folder", "--filename=" .. (cur_dir or "") .. "/" },
    }, function(success, res)
        if success and res and res.status == 0 and res.stdout then
            local dir = res.stdout:gsub("[\r\n]+$", "")
            if dir ~= "" then
                mp.set_property("screenshot-directory", dir)
                save_persistent_settings()
                mp.osd_message("Screenshot folder: " .. dir, 2.0)
                if is_open and current_page == "screenshot_page" then
                    cached_items = get_page_items("screenshot_page")
                    render()
                end
            end
        end
    end)
end

local function capture_clean_screenshot()
    ui.data = ""
    ui:update()
    mp.add_timeout(0.06, function()
        mp.commandv("screenshot")
        mp.add_timeout(0.06, function()
            if is_open then render() end
            mp.osd_message("Saved PNG (%F-%P)", 1.4)
        end)
    end)
end

local function get_screenshot_items()
    local paused = mp.get_property_bool("pause", false)
    local sub_on = is_sub_on()
    local ss_dir = get_screenshot_dir()
    local short_dir = ss_dir:match("([^/]+/?)$") or ss_dir
    return {
        { id = "ss_seekbar", seekbar = true, tall = true },
        { id = "ss_transport", icon = "video", label = "Playback & Jump", value = paused and "Paused" or "Playing", tall = true, cols = 3, pills = {
            { id = "ss_jump_back", text = "-" .. tostring(ss_jump_sec) .. "s" },
            { id = "ss_play_pause", text = paused and "Play" or "Pause", active = not paused },
            { id = "ss_jump_fwd",  text = "+" .. tostring(ss_jump_sec) .. "s" },
        }},
        { id = "ss_jump_cfg", label = "Jump Seconds", value = tostring(ss_jump_sec) .. "s", stepper = true, step_down = "ss_jsec_down", step_up = "ss_jsec_up", divider = true },
        { id = "ss_frames", icon = "camera", label = "Frame Step", value = "1 frame", tall = true, cols = 2, pills = {
            { id = "ss_prev", text = "Prev Frame" },
            { id = "ss_next", text = "Next Frame" },
        }},
        { id = "ss_sub_tog", icon = "subtitles", label = "Subtitles", switch = { "OFF", "ON" }, switch_right = sub_on, toggle_id = "sub_toggle", divider = true },
        { id = "ss_row_capture", icon = "camera", label = "Capture Screenshot", value = "PNG", divider = true },
        { id = "ss_change_dir",  icon = "file_open", label = "Save Location", value = short_dir },
        { id = "ss_row_dir",     icon = "folder", label = "Open Screenshots Folder", value = "" },
    }
end

local function get_tools_items()
    local binds = parse_input_conf()
    local is_local = (mp.get_property("path", "") ~= "" and not is_stream_url())
    return {
        { id = "keybinds",        icon = "keyboard",     label = "Key Bindings",           value = tostring(#binds) .. " keys", divider = true, has_sub = true },
        { id = "tools_matugen",   icon = "matugen_wand", label = "Matugen Theme",          switch = { "OFF", "ON" }, switch_right = matugen_enabled, toggle_id = matugen_enabled and "matugen_off" or "matugen_on" },
        { id = "tools_file_dir",  icon = "file_locate",  label = "Show in Directory",      value = "Current file", disabled = not is_local },
        { id = "tools_cfg_dir",   icon = "cfg_folder",   label = "Open mpv Config Folder", value = "~/.config/mpv" },
    }
end

local bookmarks_file = mp.command_native({ "expand-path", "~~/bookmarks.json" })
local bookmarks_list = {}
local bm_del_mode = false

local function load_bookmarks()
    local f = io.open(bookmarks_file, "r")
    if not f then bookmarks_list = {}; return end
    local parsed = utils.parse_json(f:read("*a") or "[]")
    f:close()
    bookmarks_list = (type(parsed) == "table") and parsed or {}
end

local function save_bookmarks()
    local f = io.open(bookmarks_file, "w")
    if not f then return end
    f:write(utils.format_json(bookmarks_list) or "[]")
    f:close()
end

load_bookmarks()

local function get_current_media_id()
    local path = mp.get_property("path", "") or ""
    if path == "" then return "", "" end
    if is_stream_url() then
        local title = mp.get_property("media-title", "") or path
        return path, title
    end
    local abs = mp.command_native({ "normalize-path", path }) or path
    local _, fname = utils.split_path(abs)
    local clean = (fname ~= "" and fname or abs):gsub("%.[^%.]+$", "")
    return abs, clean
end

local get_page_items

local function add_bookmark_entry(custom_note)
    local ok, err = pcall(function()
        local mid, mname = get_current_media_id()
        if mid == "" then
            mp.osd_message("Nothing playing to bookmark", 1.5)
            return
        end
        local pos = mp.get_property_number("time-pos", 0) or 0
        local chap_title = mp.get_property("chapter-metadata/title") or ""
        local label = (custom_note and custom_note ~= "") and custom_note
            or ((chap_title ~= "") and chap_title or ("Scene @ " .. format_ts(pos)))
        local new_list = { { path = mid, media = mname, time = pos, label = label } }
        for _, b in ipairs(bookmarks_list) do
            new_list[#new_list + 1] = b
        end
        bookmarks_list = new_list
        save_bookmarks()
        mp.osd_message("Bookmarked: " .. label .. " (" .. format_ts(pos) .. ")", 1.8)
        if is_open and current_page == "bookmarks" then
            cached_items = get_page_items("bookmarks")
            render()
        end
    end)
    if not ok then
        mp.osd_message("Bookmark error: " .. tostring(err), 3.0)
    end
end

local function prompt_named_bookmark()
    local pos = mp.get_property_number("time-pos", 0) or 0
    local chap_title = (mp.get_property("chapter-metadata/title") or "") or ""
    mp.command_native_async({
        name = "subprocess",
        playback_only = false,
        capture_stdout = true,
        args = {
            "zenity", "--entry",
            "--title=Add Named Bookmark",
            "--text=Bookmark label at " .. format_ts(pos) .. ":",
            "--entry-text=" .. chap_title,
        },
    }, function(success, res)
        if not success or not res or res.status ~= 0 or not res.stdout then return end
        local note = res.stdout:gsub("[\r\n]+$", ""):match("^%s*(.-)%s*$")
        if note ~= "" then
            add_bookmark_entry(note)
        end
    end)
end

local function remove_bookmarks_for_path(target_path)
    if not target_path or target_path == "" then return end
    local kept, changed = {}, false
    for _, b in ipairs(bookmarks_list) do
        if b.path == target_path then
            changed = true
        else
            kept[#kept + 1] = b
        end
    end
    if changed then
        bookmarks_list = kept
        save_bookmarks()
    end
end

local function prune_missing_bookmarks()
    local kept, changed = {}, false
    for _, b in ipairs(bookmarks_list) do
        local p_str = b.path or ""
        local is_net = (p_str:match("^https?://") ~= nil or p_str:match("^ytdl://") ~= nil)
        if p_str ~= "" and (is_net or utils.file_info(p_str) ~= nil) then
            kept[#kept + 1] = b
        else
            changed = true
        end
    end
    if changed then
        bookmarks_list = kept
        save_bookmarks()
    end
end

prune_missing_bookmarks()

local function get_bookmarks_summary()
    local mid = get_current_media_id()
    if mid == "" then return "None" end
    local cur_cnt = 0
    for _, b in ipairs(bookmarks_list) do
        if b.path == mid then cur_cnt = cur_cnt + 1 end
    end
    return (cur_cnt > 0) and (tostring(cur_cnt) .. " saved") or "None"
end

local function get_bookmarks_items()
    prune_missing_bookmarks()
    local mid = get_current_media_id()
    local has_media = (mid ~= "")
    local cur_bms = {}
    if has_media then
        for idx, b in ipairs(bookmarks_list) do
            if b.path == mid then
                cur_bms[#cur_bms + 1] = { idx = idx, bm = b }
            end
        end
    end
    if #cur_bms == 0 then bm_del_mode = false end
    local items = {
        { id = "bm_actions", icon = "bookmarks", label = "Add Bookmark", value = get_bookmarks_summary(), tall = true, cols = 3, pills = {
            { id = "bm_add_now",   text = "+ Now",    disabled = not has_media },
            { id = "bm_add_named", text = "+ Named…", disabled = not has_media },
            { id = "bm_del_mode",  text = "Delete",   active = bm_del_mode, disabled = (#cur_bms == 0) },
        }},
    }
    if #cur_bms == 0 then
        items[#items + 1] = { id = "noop", label = "No bookmarks for this file", value = "", divider = true }
        return items
    end
    for _, entry in ipairs(cur_bms) do
        items[#items + 1] = {
            id = "bm_jump",
            wrap = true,
            bm_index = entry.idx,
            icon = bm_del_mode and "trash" or "bookmarks",
            label = entry.bm.label or "Bookmark",
            value = format_ts(entry.bm.time or 0),
        }
    end
    return items
end

get_page_items = function(page)
if page == "sub_tracks" then return get_sub_tracks_items()
elseif page == "sub_settings" then return get_sub_settings_items()
elseif page == "sub_fonts" then return get_sub_fonts_items()
elseif page == "aud_tracks" then return get_aud_tracks_items()
elseif page == "aud_settings" then return get_aud_settings_items()
    elseif page == "video" then return get_video_items()
    elseif page == "stream" then return get_stream_items()
    elseif page == "playlist" then return get_playlist_items()
    elseif page == "chapters" then return get_chapters_items()
    elseif page == "navigation" then return get_navigation_items()
    elseif page == "dmenu" then return get_dmenu_items()
    elseif page == "tools" then return get_tools_items()
    elseif page == "keybinds" then return get_keybinds_items()
    elseif page == "screenshot_page" then return get_screenshot_items()
    elseif page == "bookmarks" then return get_bookmarks_items()
    elseif page == "about" then
        local u_lbl = "Check for Updates"
        if about_upd_state == "checking" then
            u_lbl = "Checking for updates..."
        elseif about_upd_state == "latest" then
            u_lbl = "Up to date  (" .. OVERDRIVE_VER .. ")"
        elseif about_upd_state == "available" then
            u_lbl = "Update: " .. (PUI.latest_tag or "New") .. "  (Open)"
        elseif about_upd_state == "no_release" then
            u_lbl = "No releases published yet"
        elseif about_upd_state == "error" then
            u_lbl = "Check failed  (Retry)"
        end
        return {
            { id = "about_hero", custom_h = 112 },
            { id = "about_btns", custom_h = 76, cols = 1, pills = {
                { id = "about_check_upd", text = u_lbl, active = (about_upd_state == "latest" or about_upd_state == "available") },
                { id = "about_open_gh",   text = "Open Overdrive GitHub Page" },
            }},
            { id = "about_credit", custom_h = 46 },
        }
    end
local sub_on = is_sub_on()
local aud_on = is_audio_on()
local hw = mp.get_property("hwdec-current", "no")
local dec_lbl = (hw and hw ~= "no" and hw ~= "") and ("HW (" .. hw .. ")") or "SW"
return {
{
id = "subtitles", label = "Subtitles", value = get_sub_summary(), tall = true,
header_switch = { "OFF", "ON" }, switch_right = sub_on, toggle_id = "sub_toggle",
pills = {
{ id = "sub_tracks", text = "Tracks" },
{ id = "sub_settings", text = "Settings" },
},
},
{
id = "audio", label = "Audio", value = get_audio_summary(), tall = true, divider = true,
header_switch = { "OFF", "ON" }, switch_right = aud_on, toggle_id = "aud_toggle",
pills = {
{ id = "aud_tracks", text = "Tracks" },
{ id = "aud_settings", text = "Settings" },
},
},
{ id = "video",      label = "Video Settings",    value = dec_lbl,                    has_sub = true },
{ id = "stream",     label = "Stream Quality",    value = get_stream_quality_label(), has_sub = true },
{ id = "playlist",   label = "Playlist",          value = get_playlist_summary(), has_sub = true },
{ id = "chapters",   label = "Chapters",          value = get_chapters_summary(), has_sub = true },
{ id = "navigation", label = "Navigation & File", value = "",                     has_sub = true },
{ id = "tools",      label = "Tools",             value = "",                     has_sub = true },
{ id = "screenshot_page", icon = "camera", label = "Screenshot", value = "", has_sub = true },
{ id = "bookmarks",  label = "Bookmarks",         value = get_bookmarks_summary(), has_sub = true },
}
end
local function get_page_title(page)
if page == "sub_tracks" then return "Subtitle Tracks"
elseif page == "sub_settings" then return "Subtitle Settings"
elseif page == "sub_fonts" then return "Subtitle Font"
elseif page == "aud_tracks" then return "Audio Tracks"
elseif page == "aud_settings" then return "Audio Settings"
    elseif page == "video" then return "Video Settings"
    elseif page == "stream" then return "Stream Quality"
    elseif page == "playlist" then return (#pl_dir_stack > 0) and pl_dir_stack[#pl_dir_stack].title or "Playlist"
    elseif page == "chapters" then return "Chapters"
    elseif page == "navigation" then return "Navigation & File"
    elseif page == "dmenu" then return "The DMenu"
    elseif page == "tools" then return "Tools"
    elseif page == "keybinds" then return "Key Bindings"
    elseif page == "screenshot_page" then return "Screenshot"
    elseif page == "bookmarks" then return "Bookmarks"
    elseif page == "about" then return "About Overdrive" end
return "More options"
end
-- ==========================================
-- LAYOUT, SCROLLING & RENDER
-- ==========================================
local function wrap_bookmark_lines(text, max_chars)
    local str = tostring(text or "")
    if #str <= max_chars then return { str } end
    local lines, cur = {}, ""
    for word in str:gmatch("%S+") do
        if cur == "" then
            cur = (#word > max_chars) and (word:sub(1, max_chars - 1) .. "…") or word
        elseif #cur + 1 + #word <= max_chars then
            cur = cur .. " " .. word
        else
            lines[#lines + 1] = cur
            if #lines == 2 then
                lines[2] = lines[2]:sub(1, math.max(1, max_chars - 1)) .. "…"
                return lines
            end
            cur = (#word > max_chars) and (word:sub(1, max_chars - 1) .. "…") or word
        end
    end
    if cur ~= "" then lines[#lines + 1] = cur end
    return lines
end

local function compute_row_rects(items, list_y, row_h, tall_h, gap, sy)
local rects = {}
local y = list_y - (sy or 0)
local total_h = 0
for i, item in ipairs(items) do
local h = row_h
if item.custom_h then h = item.custom_h * (row_h / ROW_HEIGHT)
elseif item.pills then
    local cols = item.cols or ((#item.pills > 3) and 3 or #item.pills)
    local p_rows = math.ceil(#item.pills / cols)
    h = tall_h + (p_rows - 1) * (32 * (row_h / ROW_HEIGHT))
elseif item.wrap and #(item.label or "") > 26 then
    h = 64 * (row_h / ROW_HEIGHT)
elseif item.tall then
    h = tall_h
end
rects[i] = { y = y, h = h }
y = y + h + gap
total_h = total_h + h + (i < #items and gap or 0)
end
return rects, total_h
end
-- Zero-offset rects + total height, cached per (items table identity, scale).
-- Only recomputes when the list or layout scale actually changes, instead of
-- on every frame of the 120Hz scroll/anim timers.
local function get_cached_rects(items, scale)
    if rect_cache_items ~= items or rect_cache_scale ~= scale then
        rect_cache_rects, rect_cache_total_h = compute_row_rects(
            items, 0, ROW_HEIGHT * scale, TALL_ROW_HEIGHT * scale, ROW_GAP * scale, 0
        )
        rect_cache_items, rect_cache_scale = items, scale
    end
    return rect_cache_rects, rect_cache_total_h
end
-- Absolute (on-screen) rects for the current scroll offset. Reuses table
-- objects across calls (just mutates y/h) instead of allocating a fresh
-- {y=,h=} per item per call -- this is what actually ran 100s of times/sec
-- during scrolling (render + hover/scroll timer + mouse move all called the
-- old compute_row_rects directly, each doing a full conditional pass).
local display_rects = {}
local function find_visible_range(base, view_top, view_bot)
    local n = #base
    if n == 0 then return 1, 0 end
    local lo, hi, first = 1, n, n + 1
    while lo <= hi do
        local mid = math.floor((lo + hi) * 0.5)
        local b = base[mid]
        if b.y + b.h >= view_top then
            first = mid
            hi = mid - 1
        else
            lo = mid + 1
        end
    end
    local last = first - 1
    for i = first, n do
        if base[i].y <= view_bot then
            last = i
        else
            break
        end
    end
    return first, last
end

local function get_display_rects(items, geo)
    local scale = geo.row_h / ROW_HEIGHT
    local base, total_h = get_cached_rects(items, scale)
    local offset = geo.list_y - scroll_y
    local first, last = find_visible_range(base, scroll_y - 12, scroll_y + geo.view_h + 12)
    for i = first, last do
        local b = base[i]
        local r = display_rects[i]
        if r then
            r.y = offset + b.y
            r.h = b.h
        else
            display_rects[i] = { y = offset + b.y, h = b.h }
        end
    end
    return display_rects, total_h, first, last
end
local function compute_pill_rects(pills, rx, ry, row_w, row_h, scale, cols_override)
    local p_rects = {}
    local n = #pills
    local cols = cols_override or ((n > 3) and 3 or n)
    local pill_h = math.floor(28 * scale + 0.5)
    local v_gap = math.floor(6 * scale + 0.5)
    local top_y = (pills[1] and (pills[1].id == "about_check_upd")) and math.floor(ry + 6 * scale + 0.5) or math.floor(ry + 36 * scale + 0.5)
    local gap = math.floor(7 * scale + 0.5)
    local pad = math.floor(12 * scale + 0.5)
    local x0 = math.floor(rx + pad + 0.5)
    local x1 = math.floor(rx + row_w - pad + 0.5)
    local avail_w = x1 - x0
    if n == 3 and not cols_override and pills[1] and pills[1].compact then
        local w1 = math.floor(44 * scale + 0.5)
        local rem = avail_w - w1 - gap * 2
        local w2 = math.floor(rem * 0.5 + 0.5)
        local w3 = rem - w2
        p_rects[1] = { x = x0, y = top_y, w = w1, h = pill_h }
        p_rects[2] = { x = x0 + w1 + gap, y = top_y, w = w2, h = pill_h }
        p_rects[3] = { x = x0 + w1 + w2 + gap * 2, y = top_y, w = w3, h = pill_h }
        return p_rects
    end
    for j = 1, n do
        local r_idx = math.floor((j - 1) / cols)
        local c_idx = (j - 1) % cols
        local row_start = r_idx * cols + 1
        local row_count = math.min(cols, n - row_start + 1)
        local px0 = x0 + math.floor((avail_w + gap) * c_idx / row_count + 0.5)
        local px1 = x0 + math.floor((avail_w + gap) * (c_idx + 1) / row_count - gap + 0.5)
        local py = top_y + r_idx * (pill_h + v_gap)
        p_rects[j] = { x = px0, y = py, w = px1 - px0, h = pill_h }
    end
    return p_rects
end
local function get_inline_switch_rect(rx, ry, row_w, row_h, scale)
    local pw = math.floor(84 * scale + 0.5)
    local ph = math.floor(26 * scale + 0.5)
    local px = math.floor(rx + row_w - 12 * scale - pw + 0.5)
    local py = math.floor(ry + (row_h - ph) * 0.5 + 0.5)
    return { x = px, y = py, w = pw, h = ph }
end

local function get_header_switch_rect(rx, ry, row_w, scale)
    local pw = math.floor(84 * scale + 0.5)
    local ph = math.floor(26 * scale + 0.5)
    local px = math.floor(rx + row_w - 12 * scale - pw + 0.5)
    local py = math.floor(ry + 18 * scale - ph * 0.5 + 0.5)
    return { x = px, y = py, w = pw, h = ph }
end

local function get_inline_toggle_rect(rx, ry, row_w, row_h, scale)
    local pw = math.floor(54 * scale + 0.5)
    local ph = math.floor(26 * scale + 0.5)
    local px = math.floor(rx + row_w - 12 * scale - pw + 0.5)
    local py = math.floor(ry + (row_h - ph) * 0.5 + 0.5)
    return { x = px, y = py, w = pw, h = ph }
end

local function get_inline_stepper_rects(rx, ry, row_w, row_h, scale)
    local bw = math.floor(30 * scale + 0.5)
    local bh = math.floor(26 * scale + 0.5)
    local vw = math.floor(38 * scale + 0.5)
    local x_right = math.floor(rx + row_w - 12 * scale + 0.5)
    local py = math.floor(ry + (row_h - bh) * 0.5 + 0.5)
    local r_plus = { x = x_right - bw, y = py, w = bw, h = bh }
    local val_cx = r_plus.x - vw * 0.5
    local r_minus = { x = r_plus.x - vw - bw, y = py, w = bw, h = bh }
    return r_minus, r_plus, val_cx
end

local function compute_layout(w, h, scale)
local p = ease_out(anim_t)
local margin = math.floor(12 * scale + 0.5)
local base_dw = drawer_expanded and math.min(math.floor(w * 0.72), math.floor(640 * scale)) or math.floor(DRAWER_WIDTH * scale)
local dw = base_dw
local dx = w - dw - margin
local dy = margin
local dh = h - margin * 2
local pad_x = 20 * scale
local header_y = dy + 30 * scale
local close_d = 32 * scale
local back_cx = dx + pad_x + 12 * scale
local close_cx = dx + dw - pad_x - close_d * 0.5
local exp_cx = close_cx - close_d - 6 * scale
local close_cy = header_y
local list_y = dy + ((current_page == "sub_fonts") and 136 or 62) * scale
local list_bottom = dy + dh - 14 * scale
local view_h = math.max(80, list_bottom - list_y)
local row_h = ROW_HEIGHT * scale
local tall_h = TALL_ROW_HEIGHT * scale
local row_gap = ROW_GAP * scale
local row_w = dw - pad_x * 2
return {
p = p, dw = dw, dh = dh, dx = dx, dy = dy, pad_x = pad_x, header_y = header_y,
close_d = close_d, back_cx = back_cx, close_cx = close_cx, exp_cx = exp_cx, close_cy = close_cy,
list_y = list_y, list_bottom = list_bottom, view_h = view_h,
row_h = row_h, tall_h = tall_h, row_gap = row_gap, row_w = row_w,
}
end
local function get_max_scroll(items, geo)
local scale = geo.row_h / ROW_HEIGHT
local _, total_h = get_cached_rects(items, scale)
return math.max(0, total_h - geo.view_h), total_h
end
local function ensure_row_visible(row_idx)
if not row_idx or row_idx < 1 then return end
local w, h = mp.get_osd_size()
if not w or not h or w <= 0 or h <= 0 then return end
local geo = compute_layout(w, h, get_scale(w, h))
local items = (#cached_items > 0) and cached_items or get_page_items(current_page)
local max_s = get_max_scroll(items, geo)
if max_s <= 0 then target_scroll_y = 0; return end
local scale = geo.row_h / ROW_HEIGHT
local rects = get_cached_rects(items, scale)
local r = rects[row_idx]
if not r then return end
local top_rel = r.y
local bot_rel = top_rel + r.h
if top_rel < target_scroll_y then
target_scroll_y = clamp(top_rel, 0, max_s)
elseif bot_rel > target_scroll_y + geo.view_h then
target_scroll_y = clamp(bot_rel - geo.view_h, 0, max_s)
end
end
local render_inner
render = function()
    local ok, err = pcall(render_inner)
    if not ok then mp.msg.error("render error: " .. tostring(err)) end
end
render_inner = function()
if anim_t <= 0.001 and not is_open then ui.data = ""; ui:update(); return end
local w, h = mp.get_osd_size()
if not w or not h or w <= 0 or h <= 0 then return end
local scale = get_scale(w, h)
local geo = compute_layout(w, h, scale)
local p = geo.p
local parts = {}
local dim_a = math.floor(lerp(255, 0xB8, p))
parts[#parts + 1] = string.format([[{\an7\pos(0,0)\p1\bord0\shad0\1c&H000000&\1a&H%02X&}m 0 0 l %d 0 %d %d 0 %d c{\p0}]], dim_a, w, w, h, h)
parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)\p1\bord1.2\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]], geo.dx, geo.dy, mat_pal.bord, scale_alpha(matugen_enabled and "35" or "96", p), mat_pal.bg, scale_alpha(matugen_enabled and "14" or "24", p), rounded_rect_path(geo.dw, geo.dh, 16 * scale))
local title_x = geo.dx + geo.pad_x
if current_page ~= "root" then
local b_ht = get_hp(hp_hdr, -1)
if b_ht > 0.01 then
local bd = geo.close_d * lerp(0.82, 1.06, b_ht)
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord1.5\shad0\3c&HFFFFFF&\3a&H%s&\1c&H919191&\1a&H%s&}%s{\p0}]],
geo.back_cx - bd * 0.5, geo.close_cy - bd * 0.5,
scale_alpha("28", b_ht * p), scale_alpha("56", b_ht * p),
stadium_path(bd, bd)
)
end
parts[#parts + 1] = draw_chevron_left(geo.back_cx - 1.5 * scale, geo.header_y, scale * 1.15 * lerp(1.0, 1.12, b_ht), "00", p)
title_x = geo.dx + geo.pad_x + 32 * scale
end
if current_page == "root" then
    local a0 = scale_alpha("00", p)
    local a1 = scale_alpha("28", p)
    local now_t, is_lhov = mp.get_time(), (hovered_row == -3)
    local charge_prog = logo_hold_start and clamp((now_t - logo_hold_start) / 3.0, 0.0, 1.0) or 0.0
    local hamon_el = now_t - logo_hamon_t
    local hamon_active = (hamon_el >= 0 and hamon_el < 1.05)
    local surge_el = now_t - logo_surge_t
    local surging = (surge_el >= 0 and surge_el < 0.55) or hamon_active
    local sp = hamon_active and (1.0 - hamon_el / 1.05) or (surging and (1.0 - surge_el / 0.55) or 0.0)
    local ow, oh = 164 * scale, 32 * scale
    local oy = geo.header_y - oh * 0.5
    local bw, bh = 45 * scale, 22.5 * scale
    local bx, by = title_x + 5 * scale, geo.header_y - bh * 0.5
    local charging = (charge_prog > 0)
    local active_q = LOGO_QUOTES[(logo_quote_idx > 0) and logo_quote_idx or 1]
    local next_q = LOGO_QUOTES[(logo_quote_idx % #LOGO_QUOTES) + 1]
    local elem_c = charging and next_q[2] or active_q[2]
    local tail_c = charging and next_q[3] or active_q[3]
    if surging then
        local exp = (1.0 - sp) * 14 * scale
        parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)\p1\bord1.8\shad0\3c&H%s&\3a&H%s&\1a&HFF&}%s{\p0}]], title_x - exp, oy - exp * 0.6, elem_c, scale_alpha(string.format("%02X", math.floor(255 * (1.0 - sp * 0.85))), p), rounded_rect_path(ow + exp * 2, oh + exp * 1.2, (11 + exp * 0.5) * scale))
    end
    local obc = (surging or is_lhov or charging) and elem_c or "FFFFFF"
    local oba = (surging or charge_prog > 0.7) and "08" or ((is_lhov or charging) and "30" or "BA")
    local ofc = (surging or is_lhov or charging) and elem_c or "FFFFFF"
    local ofa = surging and "C4" or (is_lhov and "E2" or "F3")
    local bbc = (surging or is_lhov or charging) and elem_c or "FFFFFF"
    local bba = (surging or is_lhov or charging) and "38" or "98"
    local jitter = charging and (math.sin(now_t * (38 + charge_prog * 45)) * (0.5 + charge_prog * 2.4) * scale) or (hamon_active and math.sin(hamon_el * 60) * 2.8 * sp * scale or 0)
    local nx = (is_lhov and 1.2 or 0.0) * scale + jitter
    local bgc = (surging or charge_prog > 0.85) and elem_c or (is_lhov and "18B8FF" or mat_pal.acc)
    parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)\p1\bord1.3\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]], title_x, oy, obc, scale_alpha(oba, p), ofc, scale_alpha(ofa, p), rounded_rect_path(ow + math.max(0, nx), oh, 11 * scale))
    if charging then
        local inner_x, inner_y = title_x + 2 * scale, oy + 2 * scale
        local inner_w, inner_h = ow - 4 * scale, oh - 4 * scale
        local fw = math.max(10 * scale, inner_w * charge_prog)
        local gclip = string.format([[\clip(%d,%d,%d,%d)]], math.floor(inner_x), math.floor(inner_y), math.floor(inner_x + fw), math.floor(inner_y + inner_h))
        local slices = 14
        local sw = fw / slices
        for s_i = 0, slices - 1 do
            local u = s_i / (slices - 1)
            local sc_hex = (u < 0.72) and lerp_bgr(tail_c, elem_c, u / 0.72) or lerp_bgr(elem_c, "FFFFFF", (u - 0.72) / 0.28)
            local sa_hex = (u > 0.82) and "68" or "96"
            parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)%s\p1\bord0\shad0\1c&H%s&\1a&H%s&}m 0 0 l %.2f 0 %.2f %.2f 0 %.2f c{\p0}]], inner_x + s_i * sw, inner_y, gclip, sc_hex, scale_alpha(sa_hex, p), sw + 1.2, sw + 1.2, inner_h, inner_h)
        end
    end
    parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)\p1\bord1.15\shad0\3c&H%s&\3a&H%s&\1c&HFFFFFF&\1a&H%s&}%s{\p0}]], bx, by, bbc, scale_alpha(bba, p), scale_alpha(is_lhov and "D8" or "E2", p), rounded_rect_path(bw, bh, bh * 0.5))
    parts[#parts + 1] = string.format([[{\an5\pos(%.2f,%.2f)\fn%s\fs%d\b1\fsp0.6\bord0\shad0\1c&H%s&\1a&H%s&}mpv]], bx + bw * 0.5, geo.header_y, TEXT_FONT, math.floor(12.2 * scale + 0.5), (surging or is_lhov or charging) and elem_c or "D4D4D4", a0)
    parts[#parts + 1] = string.format([[{\an4\pos(%.2f,%.2f)\fn%s\fs%d\b900\fsp0.4\bord0\shad0\1c&HFFFFFF&\1a&H%s&}OVERDRIVE{\1c&H%s&}!]], bx + bw + 8.5 * scale + nx, geo.header_y, TEXT_FONT, math.floor((17.8 + (hamon_active and sp * 2.0 or charge_prog * 1.2)) * scale + 0.5), a0, bgc)
else
    parts[#parts + 1] = string.format([[{\an4\pos(%.2f,%.2f)\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]], title_x, geo.header_y, TEXT_FONT, math.floor(17 * scale + 0.5), scale_alpha("00", p), get_page_title(current_page))
end
local c_ht = get_hp(hp_hdr, 0)
if c_ht > 0.01 then
local cd = geo.close_d * lerp(0.82, 1.06, c_ht)
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord1.5\shad0\3c&HFFFFFF&\3a&H%s&\1c&H919191&\1a&H%s&}%s{\p0}]],
geo.close_cx - cd * 0.5, geo.close_cy - cd * 0.5,
scale_alpha("28", c_ht * p), scale_alpha("56", c_ht * p),
stadium_path(cd, cd)
)
end
local e_ht = get_hp(hp_hdr, -2)
if e_ht > 0.01 then
local ed = geo.close_d * lerp(0.82, 1.06, e_ht)
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord1.5\shad0\3c&HFFFFFF&\3a&H%s&\1c&H919191&\1a&H%s&}%s{\p0}]],
geo.exp_cx - ed * 0.5, geo.close_cy - ed * 0.5,
scale_alpha("28", e_ht * p), scale_alpha("56", e_ht * p),
stadium_path(ed, ed)
)
end
parts[#parts + 1] = draw_expand_icon(geo.exp_cx, geo.close_cy, scale * lerp(1.0, 1.12, e_ht), drawer_expanded, p)
parts[#parts + 1] = draw_close_x(geo.close_cx, geo.close_cy, scale * lerp(1.0, 1.12, c_ht), p)
local items = (#cached_items > 0) and cached_items or get_page_items(current_page)
local max_s, total_h = get_max_scroll(items, geo)
scroll_y = clamp(scroll_y, 0, max_s)
target_scroll_y = clamp(target_scroll_y, 0, max_s)
local rects, _, first_vis, last_vis = get_display_rects(items, geo)
first_vis = first_vis or 1; last_vis = last_vis or #items
local label_fs = math.floor(14 * scale + 0.5)
local val_fs = math.floor(12 * scale + 0.5)
local pill_fs = math.floor(11.2 * scale + 0.5)
-- Clip tag so scrolled items never bleed over header or bottom edge
local clip_tag = ""
if current_page == "sub_fonts" then
    local cur_f = mp.get_property("sub-font", "Inter") or "Inter"
    local bx, by = geo.dx + geo.pad_x + 4 * scale, geo.dy + 60 * scale
    local bw, bh = geo.row_w - 8 * scale, 64 * scale
    local cx_m = geo.dx + geo.dw * 0.5
    local is_b = mp.get_property_bool("sub-bold", false)
    local sc_raw = (mp.get_property("sub-color", "#FFFFFF") or "#FFFFFF"):gsub("^#", "")
    local sc_bgr = (#sc_raw >= 6) and (sc_raw:sub(#sc_raw-1,#sc_raw) .. sc_raw:sub(#sc_raw-3,#sc_raw-2) .. sc_raw:sub(#sc_raw-5,#sc_raw-4)):upper() or "FFFFFF"
    parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)\p1\bord1.1\shad0\3c&H%s&\3a&H%s&\1c&H080808&\1a&H%s&}%s{\p0}]], bx, by, mat_pal.bord, scale_alpha("75", p), scale_alpha("22", p), rounded_rect_path(bw, bh, 11 * scale))
    parts[#parts + 1] = string.format([[{\an5\pos(%.2f,%.2f)\fn%s\fs%d\%s\bord1.4\shad1.0\3c&H000000&\4c&H000000&\1c&H%s&\1a&H%s&}The quick brown fox · 12:34]], cx_m, by + bh * 0.42, escape_ass(cur_f), math.floor(16.5 * scale + 0.5), is_b and "b1" or "b0", sc_bgr, scale_alpha("00", p))
    parts[#parts + 1] = string.format([[{\an5\pos(%.2f,%.2f)\fn%s\fs%d\b0\bord0\shad0\1c&HD4D4D4&\1a&H%s&}Preview: %s]], cx_m, by + bh * 0.78, TEXT_FONT, math.floor(9.8 * scale + 0.5), scale_alpha("35", p), escape_ass(cur_f))
    parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}m 0 0 l %.2f 0 %.2f 1.0 0 1.0 c{\p0}]], geo.dx + geo.pad_x + 8 * scale, geo.list_y - 6 * scale, scale_alpha("C6", p), geo.row_w - 16 * scale, geo.row_w - 16 * scale)
end
local cur_item = (hovered_row and hovered_row >= 1) and items[hovered_row] or nil
local hr = (hovered_row and hovered_row >= 1) and rects[hovered_row] or nil
if cur_item and cur_item.id ~= "about_credit" and cur_item.id ~= "about_hero" and cur_item.id ~= "sub_font_preview" and not cur_item.guide_toggle and not cur_item.guide_lines and not cur_item.zoom_slider and not cur_item.pills and not cur_item.toggle and not cur_item.switch and not cur_item.stepper and not cur_item.seekbar and not cur_item.disabled and hr and hr.y >= geo.list_y - 2 and hr.y + hr.h <= geo.list_bottom + 2 then
    local rht = get_hp(hp_row, hovered_row)
    local rw = geo.row_w * lerp(0.985, 1.022, rht)
    local rh = hr.h * lerp(0.96, 1.06, rht)
    local rx_p = (geo.dx + geo.pad_x) - (rw - geo.row_w) * 0.5
    local ry_p = hr.y - (rh - hr.h) * 0.5
    local col = (input_mode == "keyboard") and [[\bord1.8\3c&HFFFFFF&\3a&H12&\1c&HFFFFFF&\1a&HD2&]] or [[\bord1.8\3c&HFFFFFF&\3a&H18&\1c&HFFFFFF&\1a&HF0&]]
    parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)\p1\shad0%s}%s{\p0}]], rx_p, ry_p, col, rounded_rect_path(rw, rh, 11 * scale))
end
for i = first_vis, last_vis do
local item = items[i]
local r = rects[i]
if item and r and r.y >= geo.list_y - 2 and r.y + r.h <= geo.list_bottom + 2 then
if item.divider and (current_page == "root" or current_page == "sub_settings" or current_page == "sub_fonts") and i < last_vis then
    parts[#parts + 1] = string.format(
        [[{\an7\pos(%.2f,%.2f)%s\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}m 0 0 l %.2f 0 %.2f 1.0 0 1.0 c{\p0}]],
        geo.dx + geo.pad_x + 8 * scale, r.y + r.h + geo.row_gap * 0.5, clip_tag, scale_alpha("C6", p),
        geo.row_w - 16 * scale, geo.row_w - 16 * scale
    )
end
if item.selected then
    parts[#parts + 1] = string.format(
        [[{\an7\pos(%.2f,%.2f)%s\p1\bord1.2\shad0\3c&HFFFFFF&\3a&H%s&\1c&HFFFFFF&\1a&H%s&}%s{\p0}]],
        geo.dx + geo.pad_x, r.y, clip_tag, scale_alpha("C4", p), scale_alpha("E6", p), rounded_rect_path(geo.row_w, r.h, 11 * scale)
    )
end
local rx = geo.dx + geo.pad_x
local row_p = item.disabled and (p * 0.34) or p
local has_icon = (item.icon ~= nil and item.icon ~= "") or (current_page == "root")
local icon_cx = rx + 20 * scale
local text_x = rx + (has_icon and 38 or 14) * scale
if item.id == "sub_font_preview" then
    local bx, by = rx + 6 * scale, r.y + 4 * scale
    local bw, bh = geo.row_w - 12 * scale, r.h - 8 * scale
    local cx_m = rx + geo.row_w * 0.5
    local is_b = mp.get_property_bool("sub-bold", false)
    local sc_raw = (mp.get_property("sub-color", "#FFFFFF") or "#FFFFFF"):gsub("^#", "")
    local sc_bgr = (#sc_raw >= 6) and (sc_raw:sub(#sc_raw-1,#sc_raw) .. sc_raw:sub(#sc_raw-3,#sc_raw-2) .. sc_raw:sub(#sc_raw-5,#sc_raw-4)):upper() or "FFFFFF"
    parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)%s\p1\bord1.1\shad0\3c&H%s&\3a&H%s&\1c&H080808&\1a&H%s&}%s{\p0}]], bx, by, clip_tag, mat_pal.bord, scale_alpha("75", row_p), scale_alpha("28", row_p), rounded_rect_path(bw, bh, 11 * scale))
    parts[#parts + 1] = string.format([[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\%s\bord1.4\shad1.0\3c&H000000&\4c&H000000&\1c&H%s&\1a&H%s&}The quick brown fox · 12:34]], cx_m, by + bh * 0.42, clip_tag, escape_ass(item.font_preview or "Inter"), math.floor(16.5 * scale + 0.5), is_b and "b1" or "b0", sc_bgr, scale_alpha("00", row_p))
    parts[#parts + 1] = string.format([[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b0\bord0\shad0\1c&HD4D4D4&\1a&H%s&}Preview: %s]], cx_m, by + bh * 0.78, clip_tag, TEXT_FONT, math.floor(9.8 * scale + 0.5), scale_alpha("35", row_p), escape_ass(item.font_preview or "Inter"))
elseif item.id == "about_hero" then
    local cx_m = rx + geo.row_w * 0.5
    local a0 = scale_alpha("00", row_p)
    local l_w, l_h = 172 * scale, 34 * scale
    local lx, ly = cx_m - l_w * 0.5, r.y + 18 * scale
    local b_w, b_h = 46 * scale, 23.5 * scale
    parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)%s\p1\bord1.25\shad0\3c&HFFFFFF&\3a&H%s&\1c&HFFFFFF&\1a&H%s&}%s{\p0}]], lx, ly, clip_tag, scale_alpha("B8", row_p), scale_alpha("F3", row_p), rounded_rect_path(l_w, l_h, 11 * scale))
    parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)%s\p1\bord1.15\shad0\3c&HFFFFFF&\3a&H%s&\1c&HFFFFFF&\1a&H%s&}%s{\p0}]], lx + 5 * scale, ly + (l_h - b_h) * 0.5, clip_tag, scale_alpha("98", row_p), scale_alpha("E2", row_p), stadium_path(b_w, b_h))
    parts[#parts + 1] = string.format([[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\fsp0.6\bord0\shad0\1c&HD4D4D4&\1a&H%s&}mpv]], lx + 5 * scale + b_w * 0.5, ly + l_h * 0.5, clip_tag, TEXT_FONT, math.floor(12.4 * scale + 0.5), a0)
    parts[#parts + 1] = string.format([[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b900\fsp0.4\bord0\shad0\1c&HFFFFFF&\1a&H%s&}OVERDRIVE{\1c&H%s&}!]], lx + b_w + 14 * scale, ly + l_h * 0.5, clip_tag, TEXT_FONT, math.floor(18.2 * scale + 0.5), a0, mat_pal.acc)
    local vw, vh = 152 * scale, 24 * scale
    local vx, vy = cx_m - vw * 0.5, ly + l_h + 14 * scale
    local vcy = vy + vh * 0.5
    parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)%s\p1\bord1.0\shad0\3c&HD4D4D4&\3a&H%s&\1c&HFFFFFF&\1a&H%s&}%s{\p0}]], vx, vy, clip_tag, scale_alpha("85", row_p), scale_alpha("EC", row_p), stadium_path(vw, vh))
    do
        local kcx, kcy, ks = vx + 16 * scale, vcy - 0.25 * scale, scale * 0.88
        parts[#parts + 1] = vec_icon(rounded_rect_cw(kcx - 4.3*ks, kcy - 1.9*ks, kcx + 4.3*ks, kcy + 6.7*ks, 4.3*ks), "00", row_p, clip_tag)
        parts[#parts + 1] = vec_icon(rounded_rect_cw(kcx - 3.1*ks, kcy - 6.1*ks, kcx + 3.1*ks, kcy + 0.1*ks, 3.1*ks), "00", row_p, clip_tag)
        parts[#parts + 1] = vec_icon(rounded_rect_cw(kcx - 3.2*ks, kcy - 0.8*ks, kcx + 3.2*ks, kcy + 0.8*ks, 0.7*ks), "00", row_p, clip_tag):gsub("FFFFFF", "2B3BFF")
        parts[#parts + 1] = vec_icon(rounded_rect_cw(kcx + 0.9*ks, kcy + 0.2*ks, kcx + 2.5*ks, kcy + 3.4*ks, 0.6*ks), "00", row_p, clip_tag):gsub("FFFFFF", "2B3BFF")
        parts[#parts + 1] = vec_icon(table.concat({
            rounded_rect_cw(kcx - 1.75*ks, kcy - 4.15*ks, kcx - 0.55*ks, kcy - 2.95*ks, 0.6*ks),
            rounded_rect_cw(kcx + 0.55*ks, kcy - 4.15*ks, kcx + 1.75*ks, kcy - 2.95*ks, 0.6*ks),
            rounded_rect_cw(kcx - 0.8*ks, kcy + 1.7*ks, kcx + 0.4*ks, kcy + 2.9*ks, 0.6*ks),
            rounded_rect_cw(kcx - 0.8*ks, kcy + 3.7*ks, kcx + 0.4*ks, kcy + 4.9*ks, 0.6*ks),
        }, " "), "00", row_p, clip_tag):gsub("FFFFFF", "1E1E1E")
        parts[#parts + 1] = vec_icon(string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f c", kcx - 0.05*ks, kcy - 2.75*ks, kcx + 3.3*ks, kcy - 2.10*ks, kcx - 0.05*ks, kcy - 1.45*ks), "00", row_p, clip_tag):gsub("FFFFFF", "008CFF")
    end
    parts[#parts + 1] = string.format([[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HD4D4D4&\1a&H%s&}%s]], cx_m + 7 * scale, vcy, clip_tag, TEXT_FONT, math.floor(11.0 * scale + 0.5), a0, OVERDRIVE_VER)
elseif item.id == "about_credit" then
    local cx_m = rx + geo.row_w * 0.5
    local cred_y = math.max(r.y + 13 * scale, geo.list_bottom - 34 * scale)
    local c_kb = (hovered_row == i and hovered_pill == 1 and input_mode == "keyboard")
    local c_ht = item.disabled and 0.0 or get_hp(hp_pill, tostring(i) .. ":1")
    local a_top = scale_alpha(PUI.lerp_alpha("22", "00", c_ht), row_p)
    local a_sub = scale_alpha("48", row_p)
    local cred_label = "rayyan-404"
    local text_fs = math.floor(11.0 * scale + 0.5)
    local text_w = #cred_label * 6.0 * scale
    local gs = scale * 0.85
    local ro = 5.4 * gs
    local icon_gap = 7 * scale
    local content_w = (2 * ro) + icon_gap + text_w
    local content_l = cx_m - content_w * 0.5
    local gcx, gcy = content_l + ro, cred_y
    local text_x = content_l + 2 * ro + icon_gap
    local pill_pad = 16 * scale
    local pill_w = content_w + pill_pad * 2
    if c_ht > 0.01 then
        local px, py, pw, ph = cx_m - pill_w * 0.5, cred_y - 11 * scale, pill_w, 22 * scale
        local g = PUI.draw_pill_glow(px, py, pw, ph, c_ht, "FFFFFF", row_p, clip_tag, c_kb)
        if g then parts[#parts + 1] = g end
        parts[#parts + 1] = string.format(
            [[{\an7\pos(%.2f,%.2f)%s\p1\bord%.2f\shad0\3c&HFFFFFF&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]],
            px, py, clip_tag, lerp(1.1, c_kb and 1.85 or 1.55, c_ht),
            scale_alpha(PUI.lerp_alpha("FF", c_kb and "00" or "18", c_ht), row_p),
            c_kb and "484848" or "585858",
            scale_alpha(PUI.lerp_alpha("FF", c_kb and "96" or "B8", c_ht), row_p),
            stadium_path(pw, ph)
        )
    end
    local k = 0.5522848 * ro
    local ring_o = string.format(
        "m %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f c",
        gcx, gcy - ro, gcx + k, gcy - ro, gcx + ro, gcy - k, gcx + ro, gcy,
        gcx + ro, gcy + k, gcx + k, gcy + ro, gcx, gcy + ro,
        gcx - k, gcy + ro, gcx - ro, gcy + k, gcx - ro, gcy,
        gcx - ro, gcy - k, gcx - k, gcy - ro, gcx, gcy - ro
    )
    local ri = ro - 1.3 * scale
    local ki = 0.5522848 * ri
    local ring_i = string.format(
        "m %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f c",
        gcx, gcy - ri, gcx - ki, gcy - ri, gcx - ri, gcy - ki, gcx - ri, gcy,
        gcx - ri, gcy + ki, gcx - ki, gcy + ri, gcx, gcy + ri,
        gcx + ki, gcy + ri, gcx + ri, gcy + ki, gcx + ri, gcy,
        gcx + ri, gcy - ki, gcx + ki, gcy - ri, gcx, gcy - ri
    )
    parts[#parts + 1] = vec_icon(ring_o .. " " .. ring_i, PUI.lerp_alpha("20", "00", c_ht), row_p, clip_tag)
    parts[#parts + 1] = string.format([[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&H%s&\1a&H%s&}%s]], text_x, gcy, clip_tag, TEXT_FONT, text_fs, lerp_bgr("FFFFFF", "0000FF", c_ht), a_top, cred_label)
    parts[#parts + 1] = string.format([[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b0\bord0\shad0\1c&HD4D4D4&\1a&H%s&}Written by a beginner who has no idea why it works]], cx_m, cred_y + 18 * scale, clip_tag, TEXT_FONT, math.floor(10.0 * scale + 0.5), a_sub)
elseif item.pills then
local top_cy = r.y + 18 * scale
if has_icon then
parts[#parts + 1] = draw_row_icon(item.icon or item.id, icon_cx, top_cy, scale, "00", row_p, clip_tag)
end
if item.header_switch then
    local sr = get_header_switch_rect(rx, r.y, geo.row_w, scale)
    local lbl_txt = escape_ass(item.label)
    if item.value and item.value ~= "" then
        local avail_w = math.max(40 * scale, (sr.x - 10 * scale) - text_x)
        local est_lbl = #tostring(item.label or "") * label_fs * 0.54
        local max_v = math.max(4, math.floor((avail_w - est_lbl - 16 * scale) / (val_fs * 0.56)))
        local dv = tostring(item.value)
        local char_len = select(2, dv:gsub("[^\128-\191]", ""))
        if char_len > max_v then
            local out, cnt = {}, 0
            for ch in dv:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
                cnt = cnt + 1
                if cnt > max_v - 1 then break end
                out[#out + 1] = ch
            end
            dv = table.concat(out) .. "…"
        end
        lbl_txt = string.format(
            [[%s{\fs%d\b0\1c&HD4D4D4&\1a&H%s&} · %s]],
            lbl_txt, val_fs, scale_alpha("35", row_p), escape_ass(dv)
        )
    end
    parts[#parts + 1] = string.format(
        [[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
        text_x, top_cy, clip_tag, TEXT_FONT, label_fs, scale_alpha("00", row_p), lbl_txt
    )
    local s_idx = #item.pills + 1
    local is_s_hov = (hovered_row == i and hovered_pill == s_idx)
    local s_kb_focus = (is_s_hov and input_mode == "keyboard")
    local s_ht = item.disabled and 0.0 or get_hp(hp_pill, tostring(i) .. ":" .. tostring(s_idx))
    PUI.append_segmented_switch(parts, sr, s_ht, item.switch_right, item.header_switch, s_kb_focus, pill_fs, scale, row_p, clip_tag)
else
    parts[#parts + 1] = string.format(
        [[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
        text_x, top_cy, clip_tag, TEXT_FONT, label_fs, scale_alpha("00", row_p), escape_ass(item.label)
    )
    if item.value and item.value ~= "" then
        local disp_val = (#item.value > 20) and (item.value:sub(1, 18) .. "…") or item.value
        parts[#parts + 1] = string.format(
            [[{\an6\pos(%.2f,%.2f)%s\fn%s\fs%d\b0\bord0\shad0\1c&HD4D4D4&\1a&H%s&}%s]],
            rx + geo.row_w - 12 * scale, top_cy, clip_tag, TEXT_FONT, val_fs, scale_alpha("35", row_p), escape_ass(disp_val)
        )
    end
end
local p_rects = compute_pill_rects(item.pills, rx, r.y, geo.row_w, r.h, scale, item.cols)
for j, pill in ipairs(item.pills) do
local pr = p_rects[j]
local is_p_hov = (hovered_row == i and hovered_pill == j)
local kb_focus = (is_p_hov and input_mode == "keyboard")
local p_ht = (item.disabled or pill.disabled) and 0.0 or get_hp(hp_pill, tostring(i) .. ":" .. tostring(j))
local fill_c, fill_a, bord_c, bord_a, bord_w, txt_c = PUI.pill_hover_style(p_ht, pill.active, kb_focus)
if kb_focus and pill.active then
    if p_ht > 0.01 then
        local pad_o = 3.0 * scale
        parts[#parts + 1] = string.format(
            [[{\an7\pos(%.2f,%.2f)%s\p1\bord1.5\shad0\3c&HFFFFFF&\3a&H%s&\1a&HFF&}%s{\p0}]],
            pr.x - pad_o, pr.y - pad_o, clip_tag, scale_alpha(PUI.lerp_alpha("FF", "10", p_ht), row_p),
            stadium_path(pr.w + pad_o * 2, pr.h + pad_o * 2)
        )
    end
else
    local g = PUI.draw_pill_glow(pr.x, pr.y, pr.w, pr.h, p_ht, "FFFFFF", row_p, clip_tag, kb_focus or pill.active)
    if g then parts[#parts + 1] = g end
end
if pill.compact then
    local sw_col = pill.active and fill_c or lerp_bgr("222222", kb_focus and "484848" or "585858", p_ht)
    local sw_a = pill.active and PUI.lerp_alpha("0E", "04", p_ht) or PUI.lerp_alpha("38", kb_focus and "2C" or "24", p_ht)
    local sb_col = pill.active and lerp_bgr(mat_pal.acc, "FFFFFF", p_ht) or bord_c
    local sb_a = pill.active and PUI.lerp_alpha("20", "00", p_ht) or bord_a
    parts[#parts + 1] = string.format(
        [[{\an7\pos(%.2f,%.2f)%s\p1\bord%.2f\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]],
        pr.x, pr.y, clip_tag, bord_w, sb_col, scale_alpha(sb_a, row_p), sw_col, scale_alpha(sw_a, row_p), stadium_path(pr.w, pr.h)
    )
    local kd = pr.h - 6 * scale
    local kx = pill.active and (pr.x + pr.w - kd - 3 * scale) or (pr.x + 3 * scale)
    local ky = pr.y + 3 * scale
    parts[#parts + 1] = string.format(
        [[{\an7\pos(%.2f,%.2f)%s\p1\bord0\shad0\1c&H%s&\1a&H%s&}%s{\p0}]],
        kx, ky, clip_tag, txt_c, scale_alpha("00", row_p), stadium_path(kd, kd)
    )
else
    parts[#parts + 1] = string.format(
        [[{\an7\pos(%.2f,%.2f)%s\p1\bord%.2f\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]],
        pr.x, pr.y, clip_tag, bord_w, bord_c, scale_alpha(bord_a, row_p), fill_c, scale_alpha(fill_a, row_p), stadium_path(pr.w, pr.h)
    )
if pill.swatch then
    local sw_d = math.max(6, math.floor(7.2 * scale + 0.5))
    parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)%s\p1\bord1.0\shad0\3c&H202020&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]], pr.x + 12 * scale, pr.y + (pr.h - sw_d) * 0.5, clip_tag, scale_alpha("65", row_p), pill.swatch, scale_alpha("05", row_p), stadium_path(sw_d, sw_d))
    parts[#parts + 1] = string.format([[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&H%s&\1a&H%s&}%s]], pr.x + pr.w * 0.5 + 5 * scale, pr.y + pr.h * 0.5, clip_tag, TEXT_FONT, pill_fs, txt_c, scale_alpha("00", row_p), escape_ass(pill.text))
else
    parts[#parts + 1] = string.format([[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&H%s&\1a&H%s&}%s]], pr.x + pr.w * 0.5, pr.y + pr.h * 0.5, clip_tag, TEXT_FONT, pill_fs, txt_c, scale_alpha("00", row_p), escape_ass(pill.text))
end
end
end
elseif item.switch then
local rcy = r.y + r.h * 0.5
if has_icon then
parts[#parts + 1] = draw_row_icon(item.icon or item.id, icon_cx, rcy, scale, "00", row_p, clip_tag)
end
parts[#parts + 1] = string.format(
[[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
text_x, rcy, clip_tag, TEXT_FONT, label_fs, scale_alpha("00", row_p), escape_ass(item.label)
)
local sr = get_inline_switch_rect(rx, r.y, geo.row_w, r.h, scale)
local kb_focus = (hovered_row == i and hovered_pill == 1 and input_mode == "keyboard")
local s_ht = item.disabled and 0.0 or get_hp(hp_pill, tostring(i) .. ":1")
PUI.append_segmented_switch(parts, sr, s_ht, item.switch_right, item.switch, kb_focus, pill_fs, scale, row_p, clip_tag)
elseif item.toggle or item.switch then
local rcy = r.y + r.h * 0.5
if has_icon then
parts[#parts + 1] = draw_row_icon(item.icon or item.id, icon_cx, rcy, scale, "00", row_p, clip_tag)
end
local max_chars = has_icon and 29 or 33
if (item.value and item.value ~= "") or item.has_sub then max_chars = max_chars - 5 end
local disp_lbl = (#item.label > max_chars) and (item.label:sub(1, max_chars - 1) .. "…") or item.label
local row_font = item.font_name and escape_ass(item.font_name) or TEXT_FONT
parts[#parts + 1] = string.format(
[[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
text_x, rcy, clip_tag, row_font, label_fs, scale_alpha("00", row_p), escape_ass(disp_lbl)
)
local tr = get_inline_toggle_rect(rx, r.y, geo.row_w, r.h, scale)
local kb_focus = (hovered_row == i and hovered_pill == 1 and input_mode == "keyboard")
local on = item.toggle_on
local t_ht = item.disabled and 0.0 or get_hp(hp_pill, tostring(i) .. ":1")
local fill_c, fill_a, bord_c, bord_a, bord_w, txt_c = PUI.pill_hover_style(t_ht, on, kb_focus)
local lbl_t = item.toggle_text or (on and "ON" or "OFF")
local tg = PUI.draw_pill_glow(tr.x, tr.y, tr.w, tr.h, t_ht, "FFFFFF", row_p, clip_tag, kb_focus or on)
if tg then parts[#parts + 1] = tg end
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)%s\p1\bord%.2f\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]],
tr.x, tr.y, clip_tag, bord_w, bord_c, scale_alpha(bord_a, row_p), fill_c, scale_alpha(fill_a, row_p), stadium_path(tr.w, tr.h)
)
parts[#parts + 1] = string.format(
[[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&H%s&\1a&H%s&}%s]],
tr.x + tr.w * 0.5, tr.y + tr.h * 0.5, clip_tag, TEXT_FONT, pill_fs, txt_c, scale_alpha("00", row_p), escape_ass(lbl_t)
)
elseif item.zoom_slider then
    local top_cy = r.y + 18 * scale
    if has_icon then
        parts[#parts + 1] = draw_row_icon(item.icon or item.id, icon_cx, top_cy, scale, "00", row_p, clip_tag)
    end
    parts[#parts + 1] = string.format(
        [[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
        text_x, top_cy, clip_tag, TEXT_FONT, label_fs, scale_alpha("00", row_p), escape_ass(item.label)
    )
    local rst_w, rst_h = 46 * scale, 20 * scale
    local rst_x = rx + geo.row_w - 12 * scale - rst_w
    local rst_y = top_cy - rst_h * 0.5
    local rst_ht = item.disabled and 0.0 or get_hp(hp_pill, tostring(i) .. ":2")
    local r_fc, r_fa, r_bc, r_ba, r_bw, r_tc = PUI.pill_hover_style(rst_ht, false, false)
    local r_g = PUI.draw_pill_glow(rst_x, rst_y, rst_w, rst_h, rst_ht, "FFFFFF", row_p, clip_tag, false)
    if r_g then parts[#parts + 1] = r_g end
    parts[#parts + 1] = string.format(
        [[{\an7\pos(%.2f,%.2f)%s\p1\bord%.2f\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]],
        rst_x, rst_y, clip_tag, r_bw, r_bc, scale_alpha(r_ba, row_p), r_fc, scale_alpha(r_fa, row_p), stadium_path(rst_w, rst_h)
    )
    parts[#parts + 1] = string.format(
        [[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&H%s&\1a&H%s&}Reset]],
        rst_x + rst_w * 0.5, top_cy, clip_tag, TEXT_FONT, math.floor(9.6 * scale + 0.5), r_tc, scale_alpha("00", row_p)
    )
    parts[#parts + 1] = string.format(
        [[{\an6\pos(%.2f,%.2f)%s\fn%s\fs%d\b0\bord0\shad0\1c&HD4D4D4&\1a&H%s&}%s]],
        rst_x - 8 * scale, top_cy, clip_tag, TEXT_FONT, val_fs, scale_alpha("28", row_p), escape_ass(item.value or "100%")
    )
    local z_pct = clamp((2 ^ (mp.get_property_number("video-zoom", 0) or 0)) * 100, 10, 250)
    local frac = (z_pct <= 100) and ((z_pct - 10) / 180.0) or (0.5 + (z_pct - 100) / 300.0)
    local bar_x = rx + 14 * scale
    local bar_w = geo.row_w - 28 * scale
    local bar_h = math.max(5, math.floor(5.5 * scale + 0.5))
    local bar_y = r.y + r.h - bar_h - 15 * scale
    local tick_x = bar_x + bar_w * 0.5
    parts[#parts + 1] = string.format(
        [[{\an7\pos(%.2f,%.2f)%s\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s{\p0}]],
        bar_x, bar_y, clip_tag, scale_alpha("D8", row_p), stadium_path(bar_w, bar_h)
    )
    parts[#parts + 1] = string.format(
        [[{\an7\pos(%.2f,%.2f)%s\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}m 0 0 l 1.5 0 1.5 %.2f 0 %.2f c{\p0}]],
        tick_x - 0.75, bar_y - 3 * scale, clip_tag, scale_alpha("88", row_p), bar_h + 6 * scale, bar_h + 6 * scale
    )
    local fill_w = math.max(bar_h, bar_w * frac)
    parts[#parts + 1] = string.format(
        [[{\an7\pos(%.2f,%.2f)%s\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s{\p0}]],
        bar_x, bar_y, clip_tag, scale_alpha("12", row_p), stadium_path(fill_w, bar_h)
    )
    local knob_d = 13 * scale
    local knob_x = bar_x + bar_w * frac - knob_d * 0.5
    local knob_y = bar_y + bar_h * 0.5 - knob_d * 0.5
    parts[#parts + 1] = string.format(
        [[{\an7\pos(%.2f,%.2f)%s\p1\bord1.2\shad0\3c&H101010&\3a&H40&\1c&HFFFFFF&\1a&H%s&}%s{\p0}]],
        knob_x, knob_y, clip_tag, scale_alpha("00", row_p), stadium_path(knob_d, knob_d)
    )
elseif item.seekbar then
local top_cy = r.y + 18 * scale
local t_pos = mp.get_property_number("time-pos", 0) or 0
local t_dur = mp.get_property_number("duration", 0) or 0
local frac = (t_dur > 0) and clamp(t_pos / t_dur, 0, 1) or 0
parts[#parts + 1] = string.format(
[[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
rx + 12 * scale, top_cy, clip_tag, TEXT_FONT, val_fs, scale_alpha("00", row_p), format_ts(t_pos)
)
parts[#parts + 1] = string.format(
[[{\an6\pos(%.2f,%.2f)%s\fn%s\fs%d\b0\bord0\shad0\1c&HD4D4D4&\1a&H%s&}%s]],
rx + geo.row_w - 12 * scale, top_cy, clip_tag, TEXT_FONT, val_fs, scale_alpha("35", row_p), format_ts(t_dur)
)
local bar_x = rx + 12 * scale
local bar_w = geo.row_w - 24 * scale
local bar_h = math.max(6, math.floor(7 * scale + 0.5))
local bar_y = r.y + r.h - bar_h - 14 * scale
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)%s\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s{\p0}]],
bar_x, bar_y, clip_tag, scale_alpha("D8", row_p), stadium_path(bar_w, bar_h)
)
local fill_w = math.max(bar_h, bar_w * frac)
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)%s\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s{\p0}]],
bar_x, bar_y, clip_tag, scale_alpha("10", row_p), stadium_path(fill_w, bar_h)
)
elseif item.guide_toggle then
    local bw, bh, bx, by = geo.row_w - 12 * scale, r.h - 2 * scale, rx + 6 * scale, r.y + 1 * scale
    local is_open_g = item.guide_open
    local g_kb = (hovered_row == i and hovered_pill == 1 and input_mode == "keyboard")
    local g_ht = item.disabled and 0.0 or get_hp(hp_pill, tostring(i) .. ":1")
    local g_glow = PUI.draw_pill_glow(bx, by, bw, bh, g_ht, "FAA560", row_p, clip_tag, g_kb)
    if g_glow then parts[#parts + 1] = g_glow end
    local fill_a = PUI.lerp_alpha(is_open_g and "C2" or "E2", "B0", g_ht)
    local bord_a = PUI.lerp_alpha(is_open_g and "68" or "A4", g_kb and "00" or "18", g_ht)
    local bord_w = lerp(1.1, g_kb and 1.85 or 1.55, g_ht)
    local txt_c = lerp_bgr("FDD293", "FFFFFF", g_ht)
    local ico_c = lerp_bgr("FAA560", "FFFFFF", g_ht)
    parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)%s\p1\bord%.2f\shad0\3c&HFAA560&\3a&H%s&\1c&HFAA560&\1a&H%s&}%s{\p0}]], bx, by, clip_tag, bord_w, scale_alpha(bord_a, row_p), scale_alpha(fill_a, row_p), stadium_path(bw, bh))
    parts[#parts + 1] = draw_row_icon("info_circle", bx + 13 * scale, by + bh * 0.5, scale * 0.70, "00", row_p, clip_tag):gsub("FFFFFF", ico_c)
    parts[#parts + 1] = string.format([[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&H%s&\1a&H%s&}%s %s]], bx + 22 * scale, by + bh * 0.5, clip_tag, TEXT_FONT, math.floor(10.8 * scale + 0.5), txt_c, scale_alpha("00", row_p), escape_ass(item.label), is_open_g and "▴" or "▾")
elseif item.guide_lines then
    local pad_x = rx + 14 * scale; local line_y = r.y + 16 * scale
    local tfs = math.floor(11.8 * scale + 0.5); local dfs = math.floor(10.8 * scale + 0.5)
    parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)%s\p1\bord1.0\shad0\3c&HFFFFFF&\3a&H%s&\1c&HFFFFFF&\1a&H%s&}%s{\p0}]], rx + 6 * scale, r.y + 2 * scale, clip_tag, scale_alpha("D4", row_p), scale_alpha("F2", row_p), rounded_rect_path(geo.row_w - 12 * scale, r.h - 4 * scale, 9 * scale))
    for _, g in ipairs(item.guide_lines) do
        parts[#parts + 1] = string.format([[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]], pad_x, line_y, clip_tag, TEXT_FONT, tfs, scale_alpha("08", row_p), escape_ass(g[1]))
        parts[#parts + 1] = string.format([[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b0\bord0\shad0\1c&HD4D4D4&\1a&H%s&}%s]], pad_x, line_y + 14 * scale, clip_tag, TEXT_FONT, dfs, scale_alpha("28", row_p), escape_ass(g[2]))
        line_y = line_y + 33 * scale
    end
elseif item.stepper then
local rcy = r.y + r.h * 0.5
if has_icon then
parts[#parts + 1] = draw_row_icon(item.icon or item.id, icon_cx, rcy, scale, "00", row_p, clip_tag)
end
parts[#parts + 1] = string.format(
[[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
text_x, rcy, clip_tag, TEXT_FONT, label_fs, scale_alpha("00", row_p), escape_ass(item.label)
)
local rm, rp, vcx = get_inline_stepper_rects(rx, r.y, geo.row_w, r.h, scale)
parts[#parts + 1] = string.format(
[[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b0\bord0\shad0\1c&HD4D4D4&\1a&H%s&}%s]],
vcx, rcy, clip_tag, TEXT_FONT, val_fs, scale_alpha("28", row_p), escape_ass(item.value or "")
)
for b_idx, br in ipairs({ rm, rp }) do
local b_txt = (b_idx == 1) and "-" or "+"
local is_b_hov = (hovered_row == i and hovered_pill == b_idx)
local kb_f = (is_b_hov and input_mode == "keyboard")
local b_ht = item.disabled and 0.0 or get_hp(hp_pill, tostring(i) .. ":" .. tostring(b_idx))
local b_fc, b_fa, b_bc, b_ba, b_bw, b_tc = PUI.pill_hover_style(b_ht, false, kb_f)
local b_g = PUI.draw_pill_glow(br.x, br.y, br.w, br.h, b_ht, "FFFFFF", row_p, clip_tag, kb_f)
if b_g then parts[#parts + 1] = b_g end
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)%s\p1\bord%.2f\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]],
br.x, br.y, clip_tag, b_bw, b_bc, scale_alpha(b_ba, row_p), b_fc, scale_alpha(b_fa, row_p), stadium_path(br.w, br.h)
)
parts[#parts + 1] = string.format(
[[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&H%s&\1a&H%s&}%s]],
br.x + br.w * 0.5, br.y + br.h * 0.5, clip_tag, TEXT_FONT, pill_fs, b_tc, scale_alpha("00", row_p), b_txt
)
end
elseif item.wrap then
local rcy = r.y + r.h * 0.5
local right_x = rx + geo.row_w - 12 * scale
local disp_val = ""
if item.value and item.value ~= "" then
disp_val = tostring(item.value)
parts[#parts + 1] = string.format(
[[{\an6\pos(%.2f,%.2f)%s\fn%s\fs%d\b0\bord0\shad0\1c&HD4D4D4&\1a&H%s&}%s]],
right_x, rcy, clip_tag, TEXT_FONT, val_fs, scale_alpha("38", row_p), escape_ass(disp_val)
)
right_x = right_x - (#disp_val * val_fs * 0.6) - 10 * scale
end
local max_c = math.max(16, math.floor((right_x - text_x - 4 * scale) / (label_fs * 0.56)))
local wlines = wrap_bookmark_lines(item.label, max_c)
if #wlines == 1 then
if has_icon then parts[#parts + 1] = draw_row_icon(item.icon or item.id, icon_cx, rcy, scale, "00", row_p, clip_tag) end
parts[#parts + 1] = string.format(
[[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
text_x, rcy, clip_tag, TEXT_FONT, label_fs, scale_alpha("00", row_p), escape_ass(wlines[1])
)
else
if has_icon then parts[#parts + 1] = draw_row_icon(item.icon or item.id, icon_cx, r.y + 21 * scale, scale, "00", row_p, clip_tag) end
parts[#parts + 1] = string.format(
[[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
text_x, r.y + 21 * scale, clip_tag, TEXT_FONT, label_fs, scale_alpha("00", row_p), escape_ass(wlines[1])
)
parts[#parts + 1] = string.format(
[[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
text_x, r.y + 42 * scale, clip_tag, TEXT_FONT, label_fs, scale_alpha("15", row_p), escape_ass(wlines[2])
)
end
else
local rcy = r.y + r.h * 0.5
local r_ht = item.disabled and 0.0 or get_hp(hp_row, i)
local r_ico_s = scale * lerp(1.0, 1.12, r_ht)
local r_lbl_sc = math.floor(100.0 * lerp(1.0, 1.05, r_ht) + 0.5)
local r_val_sc = math.floor(100.0 * lerp(1.0, 1.04, r_ht) + 0.5)
if has_icon then
parts[#parts + 1] = draw_row_icon(item.icon or item.id, icon_cx, rcy, r_ico_s, "00", row_p, clip_tag)
end
local right_x = rx + geo.row_w - 12 * scale
if item.font_name then
    local h_cx = right_x - 10 * scale
    local h_kb = (hovered_row == i and hovered_pill == 2 and input_mode == "keyboard")
    local h_ht = item.disabled and 0.0 or get_hp(hp_pill, tostring(i) .. ":2")
    if h_ht > 0.01 then
        local hx, hy, hd = h_cx - 12 * scale, rcy - 12 * scale, 24 * scale
        local g = PUI.draw_pill_glow(hx, hy, hd, hd, h_ht, "FFFFFF", row_p, clip_tag, h_kb)
        if g then parts[#parts + 1] = g end
        parts[#parts + 1] = string.format(
            [[{\an7\pos(%.2f,%.2f)%s\p1\bord%.2f\shad0\3c&HFFFFFF&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]],
            hx, hy, clip_tag, lerp(1.1, h_kb and 1.85 or 1.55, h_ht),
            scale_alpha(PUI.lerp_alpha("FF", h_kb and "00" or "18", h_ht), row_p),
            h_kb and "484848" or "585858",
            scale_alpha(PUI.lerp_alpha("FF", h_kb and "96" or "B8", h_ht), row_p),
            stadium_path(hd, hd)
        )
    end
    parts[#parts + 1] = draw_heart_icon(h_cx, rcy, scale * 0.95, item.is_fav, PUI.lerp_alpha("20", "00", h_ht), row_p, clip_tag)
    right_x = h_cx - 18 * scale
end
if item.has_sub then
parts[#parts + 1] = draw_chevron_right(right_x - 3 * scale + 2.0 * scale * r_ht, rcy, r_ico_s, "35", p, clip_tag)
right_x = right_x - 16 * scale
end
local disp_val = ""
if item.value and item.value ~= "" then
disp_val = (#item.value > 20) and (item.value:sub(1, 18) .. "…") or item.value
parts[#parts + 1] = string.format(
[[{\an6\pos(%.2f,%.2f)%s\fn%s\fs%d\fscx%d\fscy%d\b0\bord0\shad0\1c&HD4D4D4&\1a&H%s&}%s]],
right_x, rcy, clip_tag, TEXT_FONT, val_fs, r_val_sc, r_val_sc, scale_alpha("38", row_p), escape_ass(disp_val)
)
right_x = right_x - (#disp_val * val_fs * 0.6) - 10 * scale
end
local avail_px = math.max(50 * scale, right_x - text_x - 8 * scale)
local max_chars = math.max(10, math.floor(avail_px / (label_fs * 0.41)))
local disp_lbl = tostring(item.label or "")
local char_len = select(2, disp_lbl:gsub("[^\128-\191]", ""))
if char_len > max_chars then
    local out, cnt = {}, 0
    for ch in disp_lbl:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        cnt = cnt + 1
        if cnt > max_chars - 1 then break end
        out[#out + 1] = ch
    end
    disp_lbl = table.concat(out) .. "…"
end
parts[#parts + 1] = string.format(
[[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\fscx%d\fscy%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
text_x, rcy, clip_tag, TEXT_FONT, label_fs, r_lbl_sc, r_lbl_sc, scale_alpha("00", row_p), escape_ass(disp_lbl)
)
end
end
end
-- Frosted Scrollbar Pill when list overflows viewport
if max_s > 1 then
local sb_w = 4.5 * scale
local sb_x = geo.dx + geo.dw - 7.5 * scale
local track_y = geo.list_y
local track_h = geo.view_h
local thumb_h = math.max(28 * scale, track_h * (geo.view_h / total_h))
local thumb_y = track_y + (scroll_y / max_s) * (track_h - thumb_h)
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s{\p0}]],
sb_x, track_y, scale_alpha("DE", p), stadium_path(sb_w, track_h)
)
parts[#parts + 1] = string.format(
[[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s{\p0}]],
sb_x, thumb_y, scale_alpha("52", p), stadium_path(sb_w, thumb_h)
)
end
local new_data = table.concat(parts, "\n")
if new_data ~= ui.data or ui.res_x ~= w or ui.res_y ~= h then
    ui.res_x, ui.res_y = w, h
    ui.data = new_data
    pcall(function() ui:update() end)
end
end
-- ==========================================
-- ANIMATION, ACTIONS & NAVIGATION
-- ==========================================
local update_hover_at_cursor

local switch_page
local function ensure_hover_anim()
    if hover_timer then return end
    last_hover_tick = mp.get_time()
    hover_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
        local now = mp.get_time()
        local dt = math.min(0.025, math.max(0.001, now - (last_hover_tick or now)))
        last_hover_tick = now
        local w, h = mp.get_osd_size()
        if not w or not h or w <= 0 or h <= 0 then return end
        local scale = get_scale(w, h)
        local geo = compute_layout(w, h, scale)
        local items = (#cached_items > 0) and cached_items or get_page_items(current_page)
        local max_s = get_max_scroll(items, geo)

        target_scroll_y = clamp(target_scroll_y, 0, max_s)
        local diff = target_scroll_y - scroll_y
        if logo_hold_start and not logo_charged and (now - logo_hold_start) >= 3.0 then
            logo_charged = true
            logo_hold_start = nil
            logo_hamon_t = now
            about_upd_state = "idle"
            switch_page("about")
            logo_quote_idx = (logo_quote_idx % #LOGO_QUOTES) + 1
            mp.commandv("script-message", "seek-zoom-pulse")
            mp.commandv("script-message", "osd-status-pill", LOGO_QUOTES[logo_quote_idx][1], LOGO_QUOTES[logo_quote_idx][2])
        end
        local hdr_act = (hovered_row == -1 or hovered_row == -2 or hovered_row == 0) and hovered_row or nil
        local row_act = (hovered_row and hovered_row >= 1) and hovered_row or nil
        local pill_act = (hovered_row and hovered_row >= 1 and hovered_pill) and (tostring(hovered_row) .. ":" .. tostring(hovered_pill)) or nil
        local d_hdr = step_hp(hp_hdr, hdr_act, dt, 14.0)
        local d_row = step_hp(hp_row, row_act, dt, 16.0)
        local d_pill = step_hp(hp_pill, pill_act, dt, 16.0)
        local hp_dirty = d_hdr or d_row or d_pill
        local logo_active = (logo_hold_start ~= nil) or ((now - logo_hamon_t) >= 0 and (now - logo_hamon_t) < 1.08) or ((now - logo_surge_t) >= 0 and (now - logo_surge_t) < 0.58)
        if math.abs(diff) > 0.15 or logo_active or hp_dirty then
            scroll_y = scroll_y + diff * (1.0 - math.exp(-dt * 24.0))
            render()
        else
            scroll_y = target_scroll_y
            if hover_timer then hover_timer:kill(); hover_timer = nil end
            last_hover_tick = nil
            if input_mode == "mouse" and update_hover_at_cursor then
                update_hover_at_cursor(true)
            end
            render()
        end
    end)
end
local close_menu

switch_page = function(page)
    if page ~= "playlist" then pl_dir_stack = {} end
    current_page = page
    cached_items = get_page_items(current_page)
    hp_row, hp_pill = {}, {}
    scroll_y = 0.0
    target_scroll_y = 0.0
    if input_mode == "keyboard" then
        hovered_row = 1
        hovered_pill = 1
        ensure_hover_anim()
    else
        hovered_row = nil
        hovered_pill = nil
        if update_hover_at_cursor then update_hover_at_cursor(true) end
    end
    render()
end

local function load_external_subtitle()
    local cur_path = mp.get_property("path", "") or ""
    local dir = utils.split_path(cur_path)
    mp.command_native_async({
        name = "subprocess",
        playback_only = false,
        capture_stdout = true,
        args = { "zenity", "--file-selection", "--title=Select Subtitle File", "--filename=" .. (dir or ""), "--file-filter=Subtitles | *.srt *.ass *.ssa *.vtt *.sub *.idx" },
    }, function(success, res)
        if success and res and res.status == 0 and res.stdout then
            local file = res.stdout:gsub("[\r\n]+$", "")
            if file ~= "" then
                mp.commandv("sub-add", file, "select")
                mp.set_property_bool("sub-visibility", true)
                cached_items = get_page_items(current_page)
                render()
            end
        end
    end)
end

local function trigger_pill_action(pill_id)
if pill_id == "sub_toggle" then
if is_sub_on() then
mp.set_property_bool("sub-visibility", false)
else
local sid = mp.get_property("sid", "no")
if sid == "no" or sid == false then mp.commandv("cycle", "sub", "up") end
mp.set_property_bool("sub-visibility", true)
end
elseif pill_id == "sub_tracks" then switch_page("sub_tracks"); return
elseif pill_id == "sub_settings" then switch_page("sub_settings"); return
elseif pill_id == "aud_toggle" then mp.commandv("cycle", "mute")
elseif pill_id == "aud_tracks" then switch_page("aud_tracks"); return
elseif pill_id == "aud_settings" then switch_page("aud_settings"); return
elseif pill_id == "aud_even_on" then
if not has_af("dynaudnorm") then mp.commandv("af", "add", "dynaudnorm=f=50:g=3:p=0.95") end
elseif pill_id == "aud_even_off" then
remove_af("dynaudnorm")
elseif pill_id == "aud_stereo_on" then mp.set_property("audio-channels", "stereo")
elseif pill_id == "aud_stereo_off" then mp.set_property("audio-channels", "auto-safe")
elseif pill_id == "aud_quiet_on" then
if not has_af("acompressor") then mp.commandv("af", "add", "acompressor=ratio=4:threshold=-20dB:attack=20:release=250") end
elseif pill_id == "aud_quiet_off" then
remove_af("acompressor")
elseif pill_id == "aud_delay_up" then mp.commandv("add", "audio-delay", "0.1")
elseif pill_id == "aud_delay_down" then mp.commandv("add", "audio-delay", "-0.1")
elseif pill_id == "aud_delay_reset" then mp.set_property_number("audio-delay", 0)
elseif pill_id == "sub_font_next" or pill_id == "sub_font_prev" then
local cur = mp.get_property("sub-font", "Inter") or "Inter"
local idx = 1
for i, f in ipairs(SUB_FONTS) do if f == cur then idx = i; break end end
local step = (pill_id == "sub_font_next") and 1 or -1
idx = ((idx - 1 + step) % #SUB_FONTS) + 1
mp.set_property("sub-font", SUB_FONTS[idx])
elseif pill_id == "sub_size_up" then mp.commandv("add", "sub-font-size", "2")
elseif pill_id == "sub_size_down" then mp.commandv("add", "sub-font-size", "-2")
elseif pill_id == "sub_size_reset" then mp.set_property_number("sub-font-size", 42)
elseif pill_id == "sub_pos_up" then mp.commandv("add", "sub-pos", "-2")
elseif pill_id == "sub_pos_down" then mp.commandv("add", "sub-pos", "2")
elseif pill_id == "sub_pos_reset" then mp.set_property_number("sub-pos", 100)
elseif pill_id:match("^sub_col_(%d+)$") then
local cidx = tonumber(pill_id:match("^sub_col_(%d+)$"))
if SUB_COLORS[cidx] then mp.set_property("sub-color", SUB_COLORS[cidx].ass) end
elseif pill_id == "sub_delay_up" then mp.commandv("add", "sub-delay", "0.1")
elseif pill_id == "sub_delay_down" then mp.commandv("add", "sub-delay", "-0.1")
elseif pill_id == "sub_delay_reset" then mp.set_property_number("sub-delay", 0)
elseif pill_id == "sub_bold_on" then mp.set_property_bool("sub-bold", true)
elseif pill_id == "sub_bold_off" then mp.set_property_bool("sub-bold", false)
elseif pill_id == "sub_edge_shadow" then
    mp.set_property("sub-border-style", "outline-and-shadow")
    mp.set_property_number("sub-border-size", 0)
    mp.set_property_number("sub-shadow-offset", 1.0)
    mp.set_property("sub-shadow-color", "#B0000000")
elseif pill_id == "sub_edge_outline" then
    mp.set_property("sub-border-style", "outline-and-shadow")
    mp.set_property("sub-back-color", "#00000000")
    mp.set_property_number("sub-border-size", 1.0)
    mp.set_property_number("sub-shadow-offset", 0)
elseif pill_id == "sub_edge_none" then
    if mp.get_property("sub-border-style") ~= "opaque-box" then
        mp.set_property("sub-border-style", "outline-and-shadow")
    end
    mp.set_property_number("sub-border-size", 0)
    mp.set_property_number("sub-shadow-offset", 0)
elseif pill_id == "sub_edge_down" then
    local soff = mp.get_property_number("sub-shadow-offset", 0) or 0
    if soff > 0.1 then
        mp.set_property_number("sub-shadow-offset", math.max(0.5, soff - 0.5))
    else
        local bsz = mp.get_property_number("sub-border-size", 2.4) or 2.4
        mp.set_property_number("sub-border-size", math.max(0.5, bsz - 0.5))
    end
elseif pill_id == "sub_edge_up" then
    local soff = mp.get_property_number("sub-shadow-offset", 0) or 0
    if soff > 0.1 then
        mp.set_property_number("sub-shadow-offset", soff + 0.5)
    else
        mp.commandv("add", "sub-border-size", "0.5")
    end
elseif pill_id == "sub_bg_on" then
    mp.set_property("sub-border-style", "opaque-box")
    mp.set_property("sub-back-color", "#B0000000")
    mp.set_property_number("sub-border-size", 4)
    mp.set_property_number("sub-shadow-offset", 0)
elseif pill_id == "sub_bg_off" then
    mp.set_property("sub-border-style", "outline-and-shadow")
    mp.set_property("sub-back-color", "#00000000")
    mp.set_property("sub-shadow-color", "#00000000")
    mp.set_property_number("sub-shadow-offset", 0)
    mp.set_property_number("sub-border-size", 2.0)
elseif pill_id == "sub_str_subtle" or pill_id == "sub_str_medium" or pill_id == "sub_str_heavy" then
    local is_sh = (mp.get_property_number("sub-shadow-offset", 0) or 0) > 0.2
    if is_sh then
        local v = (pill_id == "sub_str_subtle") and 1.4 or ((pill_id == "sub_str_heavy") and 4.0 or 2.4)
        mp.set_property_number("sub-shadow-offset", v)
        mp.set_property_number("sub-border-size", 1.2)
    else
        local v = (pill_id == "sub_str_subtle") and 1.5 or ((pill_id == "sub_str_heavy") and 3.8 or 2.5)
        mp.set_property_number("sub-border-size", v)
    end
    elseif pill_id:match("^qual_") then
        local qmap = {
            qual_auto = "bestvideo+bestaudio/best",
            qual_1080 = "bestvideo[height<=1080]+bestaudio/best[height<=1080]",
            qual_720  = "bestvideo[height<=720]+bestaudio/best[height<=720]",
            qual_480  = "bestvideo[height<=480]+bestaudio/best[height<=480]",
        }
        if qmap[pill_id] then
            local pos = mp.get_property_number("time-pos", 0) or 0
            mp.set_property("ytdl-format", qmap[pill_id])
            mp.commandv("loadfile", mp.get_property("path"), "replace", 0, "start=" .. tostring(math.floor(pos)))
        end
    elseif pill_id == "ar_auto" or pill_id == "ar_reset" then
        mp.set_property_bool("keepaspect", true)
        mp.set_property_number("panscan", 0)
        mp.set_property("video-aspect-override", "no")
    elseif pill_id == "ar_fit" then
        mp.set_property_bool("keepaspect", true)
        mp.set_property("video-aspect-override", "no")
        mp.set_property_number("panscan", 1.0)
    elseif pill_id == "ar_stretch" then
        mp.set_property_number("panscan", 0)
        mp.set_property("video-aspect-override", "no")
        mp.set_property_bool("keepaspect", false)
    elseif pill_id == "ar_16_9" then
        mp.set_property_bool("keepaspect", true)
        mp.set_property_number("panscan", 0)
        mp.set_property("video-aspect-override", "16:9")
    elseif pill_id == "ar_21_9" then
        mp.set_property_bool("keepaspect", true)
        mp.set_property_number("panscan", 0)
        mp.set_property("video-aspect-override", "21:9")
    elseif pill_id == "ar_4_3" then
        mp.set_property_bool("keepaspect", true)
        mp.set_property_number("panscan", 0)
        mp.set_property("video-aspect-override", "4:3")
    elseif pill_id == "zoom_m1" then
        mp.commandv("add", "video-zoom", "-0.05")
    elseif pill_id == "zoom_p1" then
        mp.commandv("add", "video-zoom", "0.05")
    elseif pill_id == "zoom_m2" then
        mp.commandv("add", "video-zoom", "-0.15")
    elseif pill_id == "zoom_p2" then
        mp.commandv("add", "video-zoom", "0.15")
    elseif pill_id == "zoom_reset" then
        mp.set_property_number("video-zoom", 0)
    elseif pill_id == "dec_hw" or pill_id == "dec_auto" then
        mp.set_property("hwdec", "auto-safe")
        mp.add_timeout(0.08, function() if is_open then cached_items = get_page_items(current_page); render() end end)
    elseif pill_id == "dec_vulkan" then
        mp.set_property("hwdec", "vulkan")
        mp.add_timeout(0.08, function() if is_open then cached_items = get_page_items(current_page); render() end end)
    elseif pill_id == "dec_vaapi" then
        mp.set_property("hwdec", "vaapi")
        mp.add_timeout(0.08, function() if is_open then cached_items = get_page_items(current_page); render() end end)
    elseif pill_id == "dec_nvdec" then
        mp.set_property("hwdec", "nvdec-copy")
        mp.add_timeout(0.08, function() if is_open then cached_items = get_page_items(current_page); render() end end)
    elseif pill_id == "dec_sw" then
        mp.set_property("hwdec", "no")
        mp.add_timeout(0.08, function() if is_open then cached_items = get_page_items(current_page); render() end end)
    elseif pill_id == "sh_off" then
        mp.set_property("glsl-shaders", "")
    elseif pill_id == "sh_anime4k" then
        mp.set_property("glsl-shaders", SHADER_ANIME4K)
    elseif pill_id == "sh_artcnn" then
        mp.set_property("glsl-shaders", SHADER_ARTCNN)
    elseif pill_id == "sh_cinema" then
        mp.set_property("glsl-shaders", SHADER_CINEMA)
    elseif pill_id == "nav_prev" then
        mp.commandv("playlist-prev", "weak")
    elseif pill_id == "nav_next" then
        mp.commandv("playlist-next", "weak")
    elseif pill_id == "loop_file_on" then
        mp.set_property("loop-file", "inf")
    elseif pill_id == "loop_file_off" then
        mp.set_property("loop-file", "no")
    elseif pill_id == "loop_pl_on" then
        mp.set_property("loop-playlist", "inf")
    elseif pill_id == "loop_pl_off" then
        mp.set_property("loop-playlist", "no")
    elseif pill_id == "ss_jump_back" then
        mp.commandv("seek", tostring(-ss_jump_sec), "relative+exact")
    elseif pill_id == "ss_jump_fwd" then
        mp.commandv("seek", tostring(ss_jump_sec), "relative+exact")
    elseif pill_id == "ss_play_pause" then
        mp.commandv("cycle", "pause")
    elseif pill_id == "ss_jsec_down" then
        ss_jump_sec = math.max(1, ss_jump_sec - ((ss_jump_sec > 10) and 5 or 1))
    elseif pill_id == "ss_jsec_up" then
        ss_jump_sec = math.min(120, ss_jump_sec + ((ss_jump_sec >= 10) and 5 or 1))
    elseif pill_id == "ss_prev" then
        mp.commandv("frame-back-step")
    elseif pill_id == "ss_next" then
        mp.commandv("frame-step")
    elseif pill_id == "ss_capture" then
        mp.commandv("screenshot")
        mp.osd_message("Screenshot captured", 1.2)
    elseif pill_id == "bm_add_now" then
        add_bookmark_entry(nil); return
    elseif pill_id == "bm_add_named" then
        prompt_named_bookmark(); return
    elseif pill_id == "bm_del_mode" then
        bm_del_mode = not bm_del_mode
    elseif pill_id == "about_check_upd" then
        if about_upd_state == "checking" then return end
        if about_upd_state == "available" then
            local target = PUI.latest_url or (OVERDRIVE_URL .. "/releases/latest")
            mp.command_native_async({ name = "subprocess", playback_only = false, args = { "xdg-open", target } }, function() end)
            mp.osd_message("Opening " .. target, 1.8)
            return
        end
        about_upd_state = "checking"
        PUI.latest_tag, PUI.latest_url = nil, nil
        cached_items = get_page_items("about"); render()
        local api_url = OVERDRIVE_URL:gsub("^https?://github%.com/", "https://api.github.com/repos/", 1) .. "/releases/latest"
        mp.command_native_async({
            name = "subprocess",
            playback_only = false,
            capture_stdout = true,
            args = { "curl", "-sSL", "-m", "8", "-w", "\n%{http_code}", "-H", "Accept: application/vnd.github+json", "-H", "User-Agent: mpv-overdrive", api_url },
        }, function(success, res)
            local out = (success and res and res.status == 0 and res.stdout) or ""
            local body, code = out:match("^(.*)\n(%d%d%d)%s*$")
            if code == "200" and body then
                local data = utils.parse_json(body)
                local tag = type(data) == "table" and tostring(data.tag_name or "") or ""
                if tag ~= "" then
                    local function parse_ver(v)
                        local a, b, c = tostring(v or ""):match("(%d+)%.(%d+)%.?(%d*)")
                        if not a then return nil end
                        return tonumber(a), tonumber(b), tonumber(c) or 0
                    end
                    local rm, rn, rp = parse_ver(tag)
                    local lm, ln, lp = parse_ver(OVERDRIVE_VER)
                    local newer = false
                    if rm and lm then
                        newer = (rm > lm) or (rm == lm and rn > ln) or (rm == lm and rn == ln and rp > lp)
                    else
                        newer = (tag:lower():gsub("^v", "") ~= OVERDRIVE_VER:lower():gsub("^v", ""))
                    end
                    if newer then
                        PUI.latest_tag = tag
                        PUI.latest_url = (type(data.html_url) == "string" and data.html_url ~= "") and data.html_url or (OVERDRIVE_URL .. "/releases/latest")
                        about_upd_state = "available"
                    else
                        about_upd_state = "latest"
                    end
                else
                    about_upd_state = "error"
                end
            elseif code == "404" then
                about_upd_state = "no_release"
            else
                about_upd_state = "error"
            end
            if is_open and current_page == "about" then
                cached_items = get_page_items("about")
                render()
            end
        end)
        return
    elseif pill_id == "about_open_gh" then
        mp.command_native_async({ name = "subprocess", playback_only = false, args = { "xdg-open", OVERDRIVE_URL } }, function() end)
        mp.osd_message("Opening " .. OVERDRIVE_URL, 1.6)
        return
    elseif pill_id == "matugen_on" then
        matugen_enabled = true
        refresh_matugen_palette(true)
        mp.osd_message("Matugen theme enabled", 1.4)
    elseif pill_id == "matugen_off" then
        matugen_enabled = false
        refresh_matugen_palette(true)
        mp.osd_message("Matugen theme disabled", 1.4)
    elseif pill_id == "rot_ccw" then
        local r = math.floor(mp.get_property_number("video-rotate", 0) or 0)
        mp.set_property_number("video-rotate", (r - 90) % 360)
    elseif pill_id == "rot_cw" then
        local r = math.floor(mp.get_property_number("video-rotate", 0) or 0)
        mp.set_property_number("video-rotate", (r + 90) % 360)
else
mp.osd_message("Coming in next brick: " .. pill_id, 1.0)
end
save_persistent_settings()
cached_items = get_page_items(current_page)
render()
end
local function scroll_list_by(delta_px)
    hovered_row = nil
    local w, h = mp.get_osd_size()
    if not w or not h or w <= 0 or h <= 0 then return end
    local geo = compute_layout(w, h, get_scale(w, h))
    local items = (#cached_items > 0) and cached_items or get_page_items(current_page)
    local max_s = get_max_scroll(items, geo)
    if max_s <= 0 then return end
    target_scroll_y = clamp(target_scroll_y + delta_px, 0, max_s)
    ensure_hover_anim()
end

local function move_selection(delta)
input_mode = "keyboard"
local items = (#cached_items > 0) and cached_items or get_page_items(current_page)
if #items == 0 then return end
local cur = (hovered_row and hovered_row >= 1) and hovered_row or 0
hovered_row = ((cur - 1 + delta) % #items) + 1
hovered_pill = 1
ensure_row_visible(hovered_row)
ensure_hover_anim()
render()
end
local function step_pill(delta)
input_mode = "keyboard"
local items = (#cached_items > 0) and cached_items or get_page_items(current_page)
local item = hovered_row and items[hovered_row]
if item and item.zoom_slider then
    local max_z = math.log(2.5) / math.log(2)
    local cur_z = mp.get_property_number("video-zoom", 0) or 0
    mp.set_property_number("video-zoom", clamp(cur_z + delta * 0.08, -max_z, max_z))
    save_persistent_settings(); cached_items = get_page_items(current_page); render()
elseif item and (item.pills or item.stepper or item.font_name) then
local cnt = item.header_switch and (#item.pills + 1) or (item.pills and #item.pills or 2)
if not hovered_pill then
    hovered_pill = (delta < 0) and cnt or 1
else
    hovered_pill = ((hovered_pill - 1 + delta) % cnt) + 1
end
ensure_hover_anim()
render()
elseif delta < 0 and current_page ~= "root" then
go_back_or_close()
end
end
local function activate_selected()
local items = (#cached_items > 0) and cached_items or get_page_items(current_page)
local item = hovered_row and items[hovered_row]
if not item then return end
if item.header_switch and hovered_pill == (#item.pills + 1) then
    if item.disabled then return end
    trigger_pill_action(item.toggle_id)
    return
end
if item.switch or item.toggle then
    if item.disabled or (input_mode == "mouse" and hovered_pill ~= 1) then return end
    trigger_pill_action(item.toggle_id)
elseif item.stepper then
if item.disabled or not hovered_pill then return end
trigger_pill_action((hovered_pill == 2) and item.step_up or item.step_down)
elseif item.inline and item.pills and #item.pills == 1 then
    if item.disabled or item.pills[1].disabled then return end
    trigger_pill_action(item.pills[1].id)
elseif item.pills then
local pill = hovered_pill and item.pills[hovered_pill]
if not pill or item.disabled or pill.disabled then return end
trigger_pill_action(pill.id)
elseif item.id == "toggle_hw_guide" then
    if input_mode == "mouse" and hovered_pill ~= 1 then return end
    hw_guide_open = not hw_guide_open; cached_items = get_page_items("video"); render()
elseif item.id == "toggle_sh_guide" then
    if input_mode == "mouse" and hovered_pill ~= 1 then return end
    sh_guide_open = not sh_guide_open; cached_items = get_page_items("video"); render()
elseif item.id == "toggle_aud_guide" then
    if input_mode == "mouse" and hovered_pill ~= 1 then return end
    aud_guide_open = not aud_guide_open; cached_items = get_page_items("aud_settings"); render()
elseif item.id == "sub_font_page" then
switch_page("sub_fonts")
elseif item.id == "sub_font_set" and item.font_name then
if hovered_pill == 2 then
    toggle_fav_font(item.font_name)
else
    mp.set_property("sub-font", item.font_name)
end
save_persistent_settings()
cached_items = get_page_items(current_page); render()
elseif item.id == "video" or item.id == "stream" or item.id == "playlist" or item.id == "chapters" or item.id == "navigation" or item.id == "dmenu" or item.id == "tools" or item.id == "keybinds" or item.id == "screenshot_page" or item.id == "bookmarks" then
        switch_page(item.id)
    elseif item.id == "dmenu_next" then
        if not item.disabled then trash_and_nav("next") end
    elseif item.id == "dmenu_quit" then
        if not item.disabled then trash_and_nav("quit") end
    elseif item.id == "kb_open_conf" then
        mp.command_native_async({ name = "subprocess", playback_only = false, args = { "xdg-open", input_conf_path } }, function() end)
    elseif item.id == "kb_add" then
        edit_keybinding_entry(nil)
    elseif item.id == "kb_edit" and item.kb_entry then
        edit_keybinding_entry(item.kb_entry)
    elseif item.id == "ss_row_capture" then
        capture_clean_screenshot()
    elseif item.id == "ss_change_dir" then
        choose_screenshot_dir()
    elseif item.id == "ss_row_prev" then
        mp.commandv("frame-back-step")
    elseif item.id == "ss_row_next" then
        mp.commandv("frame-step")
    elseif item.id == "ss_row_dir" then
        local dir = get_screenshot_dir()
        if dir and dir ~= "" then
            mp.command_native_async({ name = "subprocess", playback_only = false, args = { "xdg-open", dir } }, function() end)
        end
    elseif item.id == "tools_file_dir" then
        if item.disabled then return end
        local path = mp.get_property("path", "") or ""
        local dir = utils.split_path(mp.command_native({ "normalize-path", path }) or path)
        if dir and dir ~= "" then
            mp.command_native_async({ name = "subprocess", playback_only = false, args = { "xdg-open", dir } }, function() end)
        end
    elseif item.id == "tools_cfg_dir" then
        local cfg = mp.command_native({ "expand-path", "~~/" })
        if cfg and cfg ~= "" then
            mp.command_native_async({ name = "subprocess", playback_only = false, args = { "xdg-open", cfg } }, function() end)
        end
    elseif item.id == "nav_open" then
        open_media_file()
    elseif item.id == "nav_reveal" then
        if item.disabled then return end
        local path = mp.get_property("path", "") or ""
        local dir = utils.split_path(mp.command_native({ "normalize-path", path }) or path)
        if dir and dir ~= "" then
            mp.command_native_async({ name = "subprocess", playback_only = false, args = { "xdg-open", dir } }, function() end)
        end
    elseif item.id == "nav_trash" then
        if item.disabled then return end
        if mp.get_time() < trash_confirm_until then
            trash_confirm_until = 0
            trash_current_file()
        else
            trash_confirm_until = mp.get_time() + 4.0
            cached_items = get_page_items(current_page); render()
            mp.add_timeout(4.1, function() if is_open and current_page == "navigation" then cached_items = get_page_items(current_page); render() end end)
        end
    elseif item.id == "nav_quit" then
        save_persistent_settings()
        mp.commandv("quit")
    elseif item.id == "bm_jump" and item.bm_index and bookmarks_list[item.bm_index] then
        if bm_del_mode then
            local removed = table.remove(bookmarks_list, item.bm_index)
            save_bookmarks()
            mp.osd_message("Deleted: " .. (removed and removed.label or "Bookmark"), 1.5)
            cached_items = get_page_items("bookmarks")
            render()
        else
            local bm = bookmarks_list[item.bm_index]
            mp.commandv("seek", tostring(bm.time or 0), "absolute+exact")
            mp.osd_message("Jumped to: " .. (bm.label or format_ts(bm.time)), 1.5)
        end
    elseif item.id == "pl_open_dir" and item.dir_path then
        pl_dir_stack[#pl_dir_stack + 1] = { path = item.dir_path, title = item.dir_title or "Folder" }
        hovered_row = 1; hovered_pill = 1; scroll_y = 0.0; target_scroll_y = 0.0
        cached_items = get_page_items("playlist"); render()
    elseif item.id == "pl_play_file" and item.file_path then
        local pl = mp.get_property_native("playlist") or {}
        local found_idx = nil
        for idx, e in ipairs(pl) do
            local _, abs = is_local_dir(e.filename or "")
            if abs == item.file_path then found_idx = idx - 1; break end
        end
        if found_idx ~= nil then
            mp.set_property_number("playlist-pos", found_idx)
        else
            mp.commandv("loadfile", item.file_path, "replace")
        end
        mp.add_timeout(0.06, function() if is_open then cached_items = get_page_items(current_page); render() end end)
    elseif item.id == "pl_jump" and item.pl_idx ~= nil then
        mp.set_property_number("playlist-pos", item.pl_idx)
        cached_items = get_page_items(current_page); render()
    elseif item.id == "chap_jump" and item.chap_idx ~= nil then
        mp.set_property_number("chapter", item.chap_idx)
        cached_items = get_page_items(current_page); render()
    elseif item.id == "noop" or item.id == "about_hero" or item.id == "sub_font_preview" then
        return
    elseif item.id == "about_credit" then
        if input_mode == "mouse" and hovered_pill ~= 1 then return end
        mp.command_native_async({ name = "subprocess", playback_only = false, args = { "xdg-open", "https://github.com/rayyan-404" } }, function() end)
        mp.osd_message("Opening https://github.com/rayyan-404", 1.6)
        return
    elseif item.id == "sub_load_file" then
load_external_subtitle()
elseif item.id == "sub_off" then
mp.set_property_bool("sub-visibility", false)
cached_items = get_page_items(current_page); render()
elseif item.id == "sub_select" and item.sid then
mp.set_property_number("sid", item.sid)
mp.set_property_bool("sub-visibility", true)
cached_items = get_page_items(current_page); render()
elseif item.id == "aud_off" then
mp.set_property_bool("mute", true)
cached_items = get_page_items(current_page); render()
elseif item.id == "aud_select" and item.aid then
mp.set_property_number("aid", item.aid)
mp.set_property_bool("mute", false)
cached_items = get_page_items(current_page); render()
else
mp.osd_message("Coming in next brick: " .. item.label, 1.0)
end
end
local function go_back_or_close()
if current_page == "playlist" and #pl_dir_stack > 0 then
    table.remove(pl_dir_stack)
    hovered_row = 1; hovered_pill = 1; scroll_y = 0.0; target_scroll_y = 0.0
    cached_items = get_page_items("playlist"); render()
    return
end
if current_page == "sub_fonts" then switch_page("sub_settings") elseif current_page == "dmenu" then switch_page("navigation") elseif current_page == "keybinds" then switch_page("tools") elseif current_page ~= "root" then switch_page("root") else close_menu() end
end
local dragging_zoom = false
local zoom_drag_timer = nil
local function set_zoom_from_mx(mx, geo, scale)
    local bar_x = geo.dx + geo.pad_x + 14 * scale
    local bar_w = geo.row_w - 28 * scale
    local frac = clamp((mx - bar_x) / bar_w, 0, 1)
    local target_pct = (frac <= 0.5) and math.floor(10 + frac * 180 + 0.5) or math.floor(100 + (frac - 0.5) * 300 + 0.5)
    if math.abs(frac - 0.5) <= 0.022 then target_pct = 100 end
    mp.set_property_number("video-zoom", math.log(target_pct / 100.0) / math.log(2))
    save_persistent_settings()
    cached_items = get_page_items(current_page)
    render()
end
local prev_win_drag = nil
local function stop_zoom_drag()
    dragging_zoom = false
    if zoom_drag_timer then zoom_drag_timer:kill(); zoom_drag_timer = nil end
    if prev_win_drag ~= nil then mp.set_property_bool("window-dragging", prev_win_drag); prev_win_drag = nil end
end
local function start_zoom_drag()
    dragging_zoom = true
    if prev_win_drag == nil then prev_win_drag = mp.get_property_bool("window-dragging", true) end
    mp.set_property_bool("window-dragging", false)
    if zoom_drag_timer then return end
    zoom_drag_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
        if not dragging_zoom or not is_open then
            if zoom_drag_timer then zoom_drag_timer:kill(); zoom_drag_timer = nil end
            return
        end
        local mx = mp.get_mouse_pos()
        local w, h = mp.get_osd_size()
        if mx and w and h and w > 0 and h > 0 then
            local sc = get_scale(w, h)
            set_zoom_from_mx(mx, compute_layout(w, h, sc), sc)
        end
    end)
end

local function sync_bindings(active)
if active and not key_bound then
mp.add_forced_key_binding("MBTN_LEFT_DBL", "menus-dbl", function() end)
mp.add_forced_key_binding("ESC", "menus-esc", go_back_or_close)
mp.add_forced_key_binding("BS", "menus-bs", go_back_or_close)
mp.add_forced_key_binding("LEFT", "menus-left", function() step_pill(-1) end)
mp.add_forced_key_binding("RIGHT", "menus-right", function()
local items = (#cached_items > 0) and cached_items or get_page_items(current_page)
local item = hovered_row and items[hovered_row]
if item and (item.pills or item.stepper or item.zoom_slider or item.font_name) then step_pill(1) else activate_selected() end
end)
mp.add_forced_key_binding("UP", "menus-up", function() move_selection(-1) end, { repeatable = true })
mp.add_forced_key_binding("DOWN", "menus-down", function() move_selection(1) end, { repeatable = true })
mp.add_forced_key_binding("WHEEL_UP", "menus-wup", function() scroll_list_by(-192) end)
mp.add_forced_key_binding("WHEEL_DOWN", "menus-wdown", function() scroll_list_by(192) end)
mp.add_forced_key_binding("AXIS_UP", "menus-aup", function(ev)
    local s = (type(ev) == "table" and tonumber(ev.scale)) or 1.0
    scroll_list_by(-168 * s)
end, { complex = true })
mp.add_forced_key_binding("AXIS_DOWN", "menus-adown", function(ev)
    local s = (type(ev) == "table" and tonumber(ev.scale)) or 1.0
    scroll_list_by(168 * s)
end, { complex = true })
mp.add_forced_key_binding("ENTER", "menus-enter", activate_selected)
mp.add_forced_key_binding("KP_ENTER", "menus-kpenter", activate_selected)
mp.add_forced_key_binding("SPACE", "menus-space", function()
local items = (#cached_items > 0) and cached_items or get_page_items(current_page)
local item = hovered_row and items[hovered_row]
if item and item.id == "subtitles" then trigger_pill_action("sub_toggle")
elseif item and item.id == "audio" then trigger_pill_action("aud_toggle")
else activate_selected() end
end)
mp.add_forced_key_binding("MBTN_LEFT", "menus-click", function(ev)
    local ev_t = type(ev) == "table" and ev.event or "press"
if ev_t == "up" then
    stop_zoom_drag()
    if logo_hold_start then
        logo_hold_start = nil
        render()
    end
    return
end
if ev_t ~= "down" and ev_t ~= "press" then return end
local mx, my = mp.get_mouse_pos()
local w, h = mp.get_osd_size()
if not mx or not my or not w or not h then return end
local scale = get_scale(w, h)
local geo = compute_layout(w, h, scale)
if mx < geo.dx or mx > geo.dx + geo.dw or my < geo.dy or my > geo.dy + geo.dh or hovered_row == 0 then close_menu(); return end
if hovered_row == -3 then logo_hold_start = mp.get_time(); logo_charged = false; ensure_hover_anim(); render(); return end
if hovered_row == -2 then drawer_expanded = not drawer_expanded; render(); return end
if hovered_row == -1 or (current_page ~= "root" and my <= geo.header_y + 20 * scale and mx <= geo.dx + geo.pad_x + 34 * scale) then
go_back_or_close()
return
end
local items = (#cached_items > 0) and cached_items or get_page_items(current_page)
local item = hovered_row and items[hovered_row]
if item and item.zoom_slider then
    local rst_w, rst_h = 46 * scale, 20 * scale
    local rst_x = geo.dx + geo.pad_x + geo.row_w - 12 * scale - rst_w
    local rects = get_display_rects(items, geo)
    local r = rects[hovered_row]
    local rst_y = r and (r.y + 18 * scale - rst_h * 0.5) or 0
    if r and mx >= rst_x and mx <= rst_x + rst_w and my >= rst_y and my <= rst_y + rst_h then
        mp.set_property_number("video-zoom", 0)
        save_persistent_settings()
        cached_items = get_page_items(current_page)
        render()
    else
        start_zoom_drag()
        set_zoom_from_mx(mx, geo, scale)
    end
    return
end
if item and item.seekbar then
    local rects = get_display_rects(items, geo)
    local r = rects[hovered_row]
    if r then
        local bar_x = geo.dx + geo.pad_x + 12 * scale
        local bar_w = geo.row_w - 24 * scale
        local pct = clamp((mx - bar_x) / bar_w, 0, 1)
        mp.commandv("seek", tostring(pct * 100), "absolute-percent+exact")
        mp.add_timeout(0.05, function() if is_open then render() end end)
    end
    return
end
activate_selected()
end, { complex = true })
key_bound = true
elseif not active and key_bound then
for _, name in ipairs({ "menus-dbl", "menus-esc", "menus-bs", "menus-left", "menus-right", "menus-up", "menus-down", "menus-wup", "menus-wdown", "menus-aup", "menus-adown", "menus-enter", "menus-kpenter", "menus-space", "menus-click" }) do
mp.remove_key_binding(name)
end
key_bound = false
end
end
local function ensure_drawer_anim()
if anim_timer then return end
last_anim_tick = mp.get_time()
anim_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
local now = mp.get_time()
local dt = now - (last_anim_tick or now)
last_anim_tick = now
local step = dt / ANIM_DURATION
local tgt = is_open and 1.0 or 0.0
if anim_t < tgt then anim_t = math.min(tgt, anim_t + step)
elseif anim_t > tgt then anim_t = math.max(tgt, anim_t - step) end
if math.abs(anim_t - tgt) <= 0.001 then
anim_t = tgt
anim_timer:kill(); anim_timer = nil; last_anim_tick = nil
if not is_open then
hovered_row = nil; hover_close = 0.0; hl_y = nil; hl_h = nil; hl_alpha = 0.0
hp_row, hp_pill, hp_hdr = {}, {}, {}
scroll_y = 0.0; target_scroll_y = 0.0
sync_bindings(false)
end
end
render()
end)
end
local function open_menu(page)
current_page = page or "root"
cached_items = get_page_items(current_page)
scroll_y = 0.0; target_scroll_y = 0.0
if not hovered_row then hovered_row = 1; hovered_pill = 1; ensure_hover_anim() end
is_open = true
mp.set_property_bool("user-data/menu-open", true); pcall(function() mp.set_property_bool("window-dragging", false) end)
sync_bindings(true)
ensure_drawer_anim()
end
close_menu = function()
mp.set_property_bool("user-data/menu-open", false)
pcall(function() mp.set_property_bool("window-dragging", true) end)
is_open = false
ensure_drawer_anim()
end
local function toggle_menu(page)
if is_open and (not page or page == current_page) then close_menu() else open_menu(page or "root") end
end
update_hover_at_cursor = function(skip_render)
    if not is_open or anim_t < 0.3 then return end
    local mx, my = mp.get_mouse_pos()
    local w, h = mp.get_osd_size()
    if not mx or not my or not w or not h or w <= 0 or h <= 0 then return end
    local scale = get_scale(w, h)
    local geo = compute_layout(w, h, scale)
    local found_row, found_pill = nil, nil
    local dx, dy = mx - geo.close_cx, my - geo.close_cy
    local edx, edy = mx - geo.exp_cx, my - geo.close_cy
    local bdx, bdy = mx - geo.back_cx, my - geo.close_cy
    if current_page == "root" and mx >= geo.dx + geo.pad_x and mx <= geo.dx + geo.pad_x + 166 * scale and math.abs(my - geo.header_y) <= 17 * scale then
        found_row = -3
    elseif dx * dx + dy * dy <= (geo.close_d * 0.58) ^ 2 then
        found_row = 0
    elseif edx * edx + edy * edy <= (geo.close_d * 0.58) ^ 2 then
        found_row = -2
    elseif current_page ~= "root" and bdx * bdx + bdy * bdy <= (geo.close_d * 0.58) ^ 2 then
        found_row = -1
    elseif mx >= geo.dx + geo.pad_x and mx <= geo.dx + geo.pad_x + geo.row_w and my >= geo.list_y and my <= geo.list_bottom + 14 * scale then
        local items = (#cached_items > 0) and cached_items or get_page_items(current_page)
        local rects, _, first_vis, last_vis = get_display_rects(items, geo)
        for i = first_vis, last_vis do
            local r = rects[i]
            local item = items[i]
            local hit
            if item.id == "about_credit" then
                hit = my >= geo.list_bottom - 48 * scale and my <= geo.list_bottom + 14 * scale
            else
                hit = r and my >= r.y and my <= r.y + r.h
            end
            if hit then
                found_row = i
                if item.pills then
                    local p_rects = compute_pill_rects(item.pills, geo.dx + geo.pad_x, r.y, geo.row_w, r.h, scale, item.cols)
                    for j, pr in ipairs(p_rects) do
                        if mx >= pr.x and mx <= pr.x + pr.w and my >= pr.y and my <= pr.y + pr.h then
                            found_pill = j
                            break
                        end
                    end
                    if item.header_switch then
                        local sr = get_header_switch_rect(geo.dx + geo.pad_x, r.y, geo.row_w, scale)
                        if mx >= sr.x and mx <= sr.x + sr.w and my >= sr.y and my <= sr.y + sr.h then
                            found_pill = #item.pills + 1
                        end
                    end
                elseif item.switch then
                    local sr = get_inline_switch_rect(geo.dx + geo.pad_x, r.y, geo.row_w, r.h, scale)
                    if mx >= sr.x and mx <= sr.x + sr.w and my >= sr.y and my <= sr.y + sr.h then
                        found_pill = 1
                    end
                elseif item.toggle then
                    local tr = get_inline_toggle_rect(geo.dx + geo.pad_x, r.y, geo.row_w, r.h, scale)
                    if mx >= tr.x and mx <= tr.x + tr.w and my >= tr.y and my <= tr.y + tr.h then
                        found_pill = 1
                    end
                elseif item.guide_toggle then
                    local bx = geo.dx + geo.pad_x + 6 * scale
                    local bw = geo.row_w - 12 * scale
                    local by = r.y + 1 * scale
                    local bh = r.h - 2 * scale
                    if mx >= bx and mx <= bx + bw and my >= by and my <= by + bh then
                        found_pill = 1
                    end
                elseif item.id == "about_credit" and r then
                    local cx_m = geo.dx + geo.pad_x + geo.row_w * 0.5
                    local cred_y = math.max(r.y + 13 * scale, geo.list_bottom - 34 * scale)
                    local pill_w = (2 * 5.4 * scale * 0.85) + 7 * scale + (10 * 6.0 * scale) + 32 * scale
                    if math.abs(mx - cx_m) <= pill_w * 0.5 and math.abs(my - cred_y) <= 11 * scale then
                        found_pill = 1
                    end
                elseif item.zoom_slider then
                    local rst_w, rst_h = 46 * scale, 20 * scale
                    local rst_x = geo.dx + geo.pad_x + geo.row_w - 12 * scale - rst_w
                    local rst_y = r.y + 18 * scale - rst_h * 0.5
                    found_pill = (mx >= rst_x and mx <= rst_x + rst_w and my >= rst_y and my <= rst_y + rst_h) and 2 or 1
                elseif item.stepper then
                    local rm, rp = get_inline_stepper_rects(geo.dx + geo.pad_x, r.y, geo.row_w, r.h, scale)
                    if mx >= rm.x and mx <= rm.x + rm.w and my >= rm.y and my <= rm.y + rm.h then found_pill = 1
                    elseif mx >= rp.x and mx <= rp.x + rp.w and my >= rp.y and my <= rp.y + rp.h then found_pill = 2 end
                elseif item.font_name then
                    local h_cx = geo.dx + geo.pad_x + geo.row_w - 22 * scale
                    local h_cy = r.y + r.h * 0.5
                    found_pill = (math.abs(mx - h_cx) <= 13 * scale and math.abs(my - h_cy) <= 13 * scale) and 2 or 1
                end
                break
            end
        end
    end
    if found_row ~= hovered_row or found_pill ~= hovered_pill or input_mode ~= "mouse" then
        input_mode = "mouse"
        hovered_row = found_row
        hovered_pill = found_pill
        ensure_hover_anim()
        if not skip_render then render() end
    end
end

local function on_mouse_move()
    if dragging_zoom then
        local mx = mp.get_mouse_pos()
        local w, h = mp.get_osd_size()
        if mx and w and h and w > 0 and h > 0 then
            local sc = get_scale(w, h)
            set_zoom_from_mx(mx, compute_layout(w, h, sc), sc)
        end
        return
    end
    update_hover_at_cursor(false)
end
mp.register_script_message("toggle-more-menu", function(page) toggle_menu(page) end)
mp.add_forced_key_binding("Ctrl+m", "menus-key-m", function() input_mode = "keyboard"; toggle_menu("root") end)
mp.add_forced_key_binding("MBTN_RIGHT", "menus-right-click", function() input_mode = "mouse"; toggle_menu("root") end)
local last_mm_t = 0
mp.observe_property("mouse-pos", "native", function(_, pos) if not is_open or not pos or not pos.x or not pos.y then return end; local now = mp.get_time(); if now - last_mm_t < 0.008 then return end; last_mm_t = now; on_mouse_move() end)
mp.observe_property("osd-dimensions", "native", render)
for _, prop in ipairs({ "sid", "sub-visibility", "aid", "mute", "chapter", "audio-channels", "hwdec-current", "video-aspect-override", "video-rotate" }) do
mp.observe_property(prop, "string", function() if is_open then cached_items = get_page_items(current_page); render() end end)
end

mp.register_event("end-file", function(ev)
    if ev and ev.reason == "quit" then return end
    if not is_open then mp.set_property_bool("user-data/menu-open", false) end
end)
mp.register_event("file-loaded", function()
    mp.add_forced_key_binding("MBTN_RIGHT", "menus-right-click", function() input_mode = "mouse"; toggle_menu("root") end)
    mp.set_property_bool("user-data/menu-open", is_open)
    if is_open then
        cached_items = get_page_items(current_page)
        render()
    end
end)

mp.add_periodic_timer(1.5, function()
    if matugen_enabled then
        local old_acc = mat_pal.acc
        refresh_matugen_palette(false)
        if is_open and mat_pal.acc ~= old_acc then render() end
    end
end)
