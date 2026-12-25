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


local TEXT_FONT = "Inter"
local ui = mp.create_osd_overlay("ass-events")
ui.z = 16

local pinned = false
local hide_timer = nil
local tick_timer = nil

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
local function get_scale(w, h) return clamp(math.min(w / 1280, h / 720), 0.72, 1.45) * 1.18 end

local function fmt_rem(seconds)
    if not seconds or seconds <= 0 then return "0m 0s" end
    local m = math.floor(seconds / 60)
    local s = math.floor(seconds % 60)
    local h = math.floor(m / 60)
    m = m % 60
    if h > 0 then return string.format("%dh %dm", h, m) end
    return string.format("%dm %ds", m, s)
end

local function rrect(w, h, r)
    r = math.min(r, w * 0.5, h * 0.5)
    local k = 0.5522848 * r
    return string.format(
        "m %.2f 0 l %.2f 0 b %.2f 0 %.2f %.2f %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f b %.2f %.2f 0 %.2f 0 %.2f l 0 %.2f b 0 %.2f %.2f 0 %.2f 0 c",
        r, w - r, w - r + k, w, r - k, w, r, w, h - r, w, h - r + k, w - r + k, h, w - r, h,
        r, h, r - k, h, h - r + k, h - r, r, r - k, r - k, r
    )
end

local function draw_info_icon(kind, cx, cy, s)
    local k = 0.5522848
    local path = ""
    if kind == "play" then
        path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f c",
            cx - 3.6 * s, cy - 4.8 * s, cx + 5.2 * s, cy, cx - 3.6 * s, cy + 4.8 * s)
    elseif kind == "clock" then
        local ro, ri = 5.2 * s, 3.8 * s
        path = string.format(
            "m %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f c " ..
            "m %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f c " ..
            "m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx, cy - ro, cx + k*ro, cy - ro, cx + ro, cy - k*ro, cx + ro, cy,
            cx + ro, cy + k*ro, cx + k*ro, cy + ro, cx, cy + ro,
            cx - k*ro, cy + ro, cx - ro, cy + k*ro, cx - ro, cy,
            cx - ro, cy - k*ro, cx - k*ro, cy - ro, cx, cy - ro,
            cx, cy - ri, cx - k*ri, cy - ri, cx - ri, cy - k*ri, cx - ri, cy,
            cx - ri, cy + k*ri, cx - k*ri, cy + ri, cx, cy + ri,
            cx + k*ri, cy + ri, cx + ri, cy + k*ri, cx + ri, cy,
            cx + ri, cy - k*ri, cx + k*ri, cy - ri, cx, cy - ri,
            cx - 0.65*s, cy - 3.0*s, cx + 0.65*s, cy - 3.0*s, cx + 0.65*s, cy + 0.6*s, cx - 0.65*s, cy + 0.6*s,
            cx - 0.4*s, cy - 0.6*s, cx + 2.6*s, cy - 0.6*s, cx + 2.6*s, cy + 0.65*s, cx - 0.4*s, cy + 0.65*s
        )
    elseif kind == "finish" then
        local pole = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - 4.2*s, cy - 5.2*s, cx - 2.9*s, cy - 5.2*s, cx - 2.9*s, cy + 5.2*s, cx - 4.2*s, cy + 5.2*s)
        local flag = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - 2.6*s, cy - 4.8*s, cx + 5.0*s, cy - 4.8*s, cx + 5.0*s, cy + 0.6*s, cx - 2.6*s, cy + 0.6*s)
        path = pole .. " " .. flag
    end
    return string.format([[{\an7\pos(0,0)\p1\bord0\shad0\1c&HFFFFFF&\1a&H0A&}%s{\p0}]], path)
end

local function clear_osd()
    if ui.data ~= "" then ui.data = ""; ui:update() end
end

local function render_info()
    local w, h = mp.get_osd_size()
    if not w or not h or w <= 0 or h <= 0 then return end
    local sc = get_scale(w, h)
    local pos = mp.get_property_osd("time-pos", "00:00")
    local dur = mp.get_property_osd("duration", "00:00")
    local rem_secs = mp.get_property_number("time-remaining", 0) or 0
    local rem_str = fmt_rem(rem_secs)
    local clock = os.date("%H:%M")
    local finish_time = os.date("%H:%M", os.time() + math.floor(rem_secs))

    local rows = {
        { "play",   string.format("%s / %s  (-%s)", pos, dur, rem_str) },
        { "clock",  string.format("System Time  \194\183  %s", clock) },
        { "finish", string.format("Finishes at  \194\183  %s", finish_time) },
    }

    local card_w = 278 * sc
    local row_h = 25 * sc
    local pad_x = 16 * sc
    local pad_y = 11 * sc
    local card_h = pad_y * 2 + #rows * row_h
    local cx = 22 * sc
    local cy = 66 * sc

    local out = {
        string.format(
            [[{\an7\pos(%.2f,%.2f)\p1\bord1.2\shad0\3c&H%s&\3a&H96&\1c&H%s&\1a&H34&}%s{\p0}]],
            cx, cy, mat_c.bord, mat_c.bg, rrect(card_w, card_h, 13 * sc)
        )
    }

    if pinned then
        local dot_d = 6 * sc
        out[#out + 1] = string.format(
            [[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&H0AD6FF&\1a&H08&}%s{\p0}]],
            cx + card_w - pad_x - dot_d, cy + pad_y + 3 * sc, rrect(dot_d, dot_d, dot_d * 0.5)
        )
    end

    local fs = math.floor(12.2 * sc + 0.5)
    for i, r in ipairs(rows) do
        local ry = cy + pad_y + (i - 0.5) * row_h
        out[#out + 1] = draw_info_icon(r[1], cx + pad_x + 6 * sc, ry, sc * 0.95)
        out[#out + 1] = string.format(
            [[{\an4\pos(%.2f,%.2f)\fn%s\fs%d\%s\bord0\shad0\1c&HFFFFFF&\1a&H0A&}%s]],
            cx + pad_x + 21 * sc, ry, TEXT_FONT, fs, (i == 1) and "b1" or "b0", r[2]
        )
    end

    ui.res_x, ui.res_y, ui.data = w, h, table.concat(out, "\n")
    ui:update()
end

local function show_custom_osd()
    if hide_timer then hide_timer:kill(); hide_timer = nil end
    render_info()
    if not pinned then
        hide_timer = mp.add_timeout(3.0, function()
            hide_timer = nil
            if not pinned then clear_osd() end
        end)
    end
end

local function toggle_persistent_osd()
    pinned = not pinned
    if hide_timer then hide_timer:kill(); hide_timer = nil end
    if pinned then
        render_info()
        if not tick_timer then
            tick_timer = mp.add_periodic_timer(1.0, function()
                if pinned then render_info() end
            end)
        end
    else
        if tick_timer then tick_timer:kill(); tick_timer = nil end
        clear_osd()
    end
end

mp.add_forced_key_binding("t", "show_custom_osd", show_custom_osd)
mp.add_forced_key_binding("T", "toggle_persistent_osd", toggle_persistent_osd)
mp.observe_property("user-data/matugen-theme", "bool", function() sync_mat_hud(true); if ui.data ~= "" then render_info() end end)
mp.observe_property("osd-dimensions", "native", function()
    if ui.data ~= "" then render_info() end
end)
