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

local FRAME_INTERVAL, ANIM_DUR, TEXT_FONT = 1 / 120, 0.16, "Inter"
local ui = mp.create_osd_overlay("ass-events"); ui.z = 30
local is_open, anim_t, scroll_y, target_scroll, anim_timer, key_bound = false, 0.0, 0.0, 0.0, nil, false

local SECTIONS = {
    { num = "01", title = "PLAYBACK & SEEK", col = "0AD6FF", items = {
        { "SPACE", "Play / Pause" },
        { "LEFT / RIGHT", "Exact Seek -3s / +3s (+ Zoom Pulse)" },
        { "A / D", "Exact Seek -10s / +10s (+ Zoom Pulse)" },
        { "CTRL + LEFT / RIGHT", "Previous / Next Chapter" },
        { ", / .", "Step Backward / Forward 1 Frame" },
        { "[ / ]", "Playback Speed -0.25x / +0.25x" },
        { "BACKSPACE", "Reset Speed to 1.0x" },
        { "P / SHIFT + P", "Open Playlist / Previous File" },
        { "L", "Toggle Single-File Loop" },
    }},
    { num = "02", title = "AUDIO & VOLUME", col = "80DE4A", items = {
        { "W / S", "Volume +10% / -10%" },
        { "UP / DOWN", "Volume +5% / -5%" },
        { "M", "Toggle Mute" },
        { "N / SHIFT + N", "Cycle Audio Fwd / Back (OSD Pill)" },
        { "SHIFT + M", "Open Audio Tracks Drawer" },
        { "CTRL + ALT + A", "Cycle Audio Mode" },
    }},
    { num = "03", title = "SUBTITLES", col = "FAA560", items = {
        { "V / SHIFT + V", "Cycle Subs Fwd / Back (OSD Pill)" },
        { "SHIFT + C", "Open Subtitle Tracks Drawer" },
        { "C", "Toggle Subtitle Visibility" },
        { "Z / X", "Subtitle Delay -0.1s / +0.1s" },
        { "CTRL + Z", "Reset Subtitle Delay to 0s" },
        { "CTRL + UP / DOWN", "Move Subtitles Higher / Lower" },
        { "CTRL + SHIFT + R", "Reset Subtitle Position" },
    }},
    { num = "04", title = "VIDEO, UI & TOOLS", col = "D8B4FE", items = {
        { "= / -", "Zoom In / Out (+1% / -1%)" },
        { "CTRL + R", "Reset Video Zoom & Pan" },
        { "CTRL + C", "Open Chapters Drawer" },
        { "CTRL + B", "Open Bookmarks Drawer" },
        { "CTRL + M", "Toggle Overdrive Command Drawer" },
        { "K", "Toggle This Hotkeys Cheatsheet" },
        { "CTRL + H", "Toggle Top-Left Hardware Info Pill" },
        { "CTRL + D", "Open The DMenu (Move File to Trash)" },
        { "CTRL + S", "Capture Screenshot (PNG)" },
        { "F / ENTER / ESC", "Toggle / Exit Fullscreen" },
        { "I / T", "Toggle Tech Stats / Flash Clock OSD" },
        { "Q", "Quit mpv" },
    }},
    { num = "05", title = "MOUSE CONTROLS", col = "7373FF", items = {
        { "RIGHT CLICK", "Toggle Overdrive Drawer (or Cycle Bar Item)" },
        { "SHIFT + LEFT CLICK", "Fine-Step -3s / +3s on Center ±10s Buttons" },
        { "SCROLL WHEEL", "Adjust Volume / Speed / Scroll Drawer" },
    }},
}

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
local function ease_out(t) local u = 1 - clamp(t, 0, 1); return 1 - u * u * u end
local function get_scale(w, h) return clamp(math.min(w / 1280, h / 720), 0.72, 1.45) * 1.12 end
local function sa(hex, mult) local a = tonumber(hex or "00", 16) or 0; return string.format("%02X", math.floor(255 * (1 - (1 - a / 255) * mult) + 0.5)) end
local function esc(s) return tostring(s or ""):gsub("{", "\\{"):gsub("}", "\\}") end
local function rrect(w, h, r) r = math.min(r, w * 0.5, h * 0.5); local k = 0.5522848 * r; return string.format("m %.2f 0 l %.2f 0 b %.2f 0 %.2f %.2f %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f b %.2f %.2f 0 %.2f 0 %.2f l 0 %.2f b 0 %.2f %.2f 0 %.2f 0 c", r, w-r, w-r+k, w, r-k, w, r, w, h-r, w, h-r+k, w-r+k, h, w-r, h, r, h, r-k, h, h-r+k, h-r, r, r-k, r-k, r) end
local function draw_cs_icon(kind, cx, cy, s, col, alpha_hex, clip)
    local k = 0.5522848
    local path = ""
    if kind == "play" then
        path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f c", cx - 3.2*s, cy - 4.2*s, cx + 4.4*s, cy, cx - 3.2*s, cy + 4.2*s)
    elseif kind == "seek" then
        path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f c",
            cx - 4.4*s, cy - 3.4*s, cx + 0.2*s, cy, cx - 4.4*s, cy + 3.4*s,
            cx + 0.4*s, cy - 3.4*s, cx + 5.0*s, cy, cx + 0.4*s, cy + 3.4*s)
    elseif kind == "chapter" then path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx-4.2*s, cy-3.8*s, cx+2.2*s, cy, cx-4.2*s, cy+3.8*s, cx+2.8*s, cy-3.8*s, cx+4.4*s, cy-3.8*s, cx+4.4*s, cy+3.8*s, cx+2.8*s, cy+3.8*s)
    elseif kind == "frame" then path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f c", cx-4.4*s, cy-3.8*s, cx-2.8*s, cy-3.8*s, cx-2.8*s, cy+3.8*s, cx-4.4*s, cy+3.8*s, cx-1.2*s, cy-3.8*s, cx+4.4*s, cy, cx-1.2*s, cy+3.8*s)
    elseif kind == "speed" then path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx-4.6*s, cy+1.8*s, cx+4.6*s, cy+1.8*s, cx+4.6*s, cy+3.2*s, cx-4.6*s, cy+3.2*s, cx-0.6*s, cy+1.8*s, cx+2.8*s, cy-2.6*s, cx+3.8*s, cy-1.6*s, cx+0.6*s, cy+2.4*s)
    elseif kind == "playlist" then path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx-4.4*s, cy-3.4*s, cx+4.4*s, cy-3.4*s, cx+4.4*s, cy-2.0*s, cx-4.4*s, cy-2.0*s, cx-4.4*s, cy-0.7*s, cx+4.4*s, cy-0.7*s, cx+4.4*s, cy+0.7*s, cx-4.4*s, cy+0.7*s, cx-4.4*s, cy+2.0*s, cx+2.0*s, cy+2.0*s, cx+2.0*s, cy+3.4*s, cx-4.4*s, cy+3.4*s)
    elseif kind == "loop" then local hw,hh,st=4.8*s,3.2*s,1.2*s; path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx-hw, cy-hh, cx+hw, cy-hh, cx+hw, cy+hh, cx-hw, cy+hh, cx-hw+st, cy-hh+st, cx-hw+st, cy+hh-st, cx+hw-st, cy+hh-st, cx+hw-st, cy-hh+st)
    elseif kind == "mute" then path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx-4.6*s, cy-1.8*s, cx-2.2*s, cy-1.8*s, cx+0.6*s, cy-4.0*s, cx+0.6*s, cy+4.0*s, cx-2.2*s, cy+1.8*s, cx-4.6*s, cy+1.8*s, cx+2.0*s, cy-2.0*s, cx+5.4*s, cy+1.2*s, cx+4.6*s, cy+2.0*s, cx+1.2*s, cy-1.2*s, cx+4.6*s, cy-2.0*s, cx+5.4*s, cy-1.2*s, cx+2.0*s, cy+2.0*s, cx+1.2*s, cy+1.2*s)
    elseif kind == "full" then path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx-4.6*s, cy-4.0*s, cx-1.4*s, cy-4.0*s, cx-1.4*s, cy-2.6*s, cx-4.6*s, cy-2.6*s, cx+1.4*s, cy+2.6*s, cx+4.6*s, cy+2.6*s, cx+4.6*s, cy+4.0*s, cx+1.4*s, cy+4.0*s)
    elseif kind == "trash" then path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx-4.4*s, cy-3.2*s, cx+4.4*s, cy-3.2*s, cx+4.4*s, cy-2.0*s, cx-4.4*s, cy-2.0*s, cx-3.2*s, cy-1.4*s, cx+3.2*s, cy-1.4*s, cx+2.6*s, cy+4.2*s, cx-2.6*s, cy+4.2*s)
    elseif kind == "power" then path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c", cx-0.8*s, cy-4.6*s, cx+0.8*s, cy-4.6*s, cx+0.8*s, cy+0.4*s, cx-0.8*s, cy+0.4*s, cx-3.6*s, cy-2.2*s, cx+3.6*s, cy-2.2*s, cx+3.6*s, cy+4.2*s, cx-3.6*s, cy+4.2*s)
    elseif kind == "vol" then
        path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - 4.6*s, cy - 1.8*s, cx - 2.2*s, cy - 1.8*s, cx + 0.6*s, cy - 4.0*s, cx + 0.6*s, cy + 4.0*s, cx - 2.2*s, cy + 1.8*s, cx - 4.6*s, cy + 1.8*s,
            cx + 2.0*s, cy - 2.0*s, cx + 3.1*s, cy - 2.0*s, cx + 3.1*s, cy + 2.0*s, cx + 2.0*s, cy + 2.0*s,
            cx + 4.0*s, cy - 3.4*s, cx + 5.1*s, cy - 3.4*s, cx + 5.1*s, cy + 3.4*s, cx + 4.0*s, cy + 3.4*s)
    elseif kind == "aud" then
        local ro, ri = 4.5*s, 3.2*s
        path = string.format("m %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f l %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - ro, cy + 1.2*s, cx - ro, cy - 0.2*s, cx - ro, cy - 0.2*s - k*ro, cx - k*ro, cy - 0.2*s - ro, cx, cy - 0.2*s - ro,
            cx + k*ro, cy - 0.2*s - ro, cx + ro, cy - 0.2*s - k*ro, cx + ro, cy - 0.2*s, cx + ro, cy + 1.2*s, cx + ri, cy + 1.2*s, cx + ri, cy - 0.2*s,
            cx + ri, cy - 0.2*s - k*ri, cx + k*ri, cy - 0.2*s - ri, cx, cy - 0.2*s - ri, cx - k*ri, cy - 0.2*s - ri, cx - ri, cy - 0.2*s - k*ri, cx - ri, cy - 0.2*s, cx - ri, cy + 1.2*s,
            cx - ro, cy + 0.4*s, cx - ro + 1.8*s, cy + 0.4*s, cx - ro + 1.8*s, cy + 4.0*s, cx - ro, cy + 4.0*s,
            cx + ro - 1.8*s, cy + 0.4*s, cx + ro, cy + 0.4*s, cx + ro, cy + 4.0*s, cx + ro - 1.8*s, cy + 4.0*s)
    elseif kind == "sub" then
        local hw, hh, st = 5.0*s, 3.8*s, 1.2*s
        path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - hw, cy - hh, cx + hw, cy - hh, cx + hw, cy + hh, cx - hw, cy + hh,
            cx - hw + st, cy - hh + st, cx - hw + st, cy + hh - st, cx + hw - st, cy + hh - st, cx + hw - st, cy - hh + st,
            cx - 2.6*s, cy + 0.7*s, cx + 2.6*s, cy + 0.7*s, cx + 2.6*s, cy + 1.8*s, cx - 2.6*s, cy + 1.8*s)
    elseif kind == "zoom" then
        path = rrect(6.8*s, 6.8*s, 3.4*s):gsub("m ", string.format("m %.2f %.2f ", cx - 4.2*s, cy - 4.2*s))
        path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - 4.2*s, cy - 4.2*s, cx + 1.8*s, cy - 4.2*s, cx + 1.8*s, cy + 1.8*s, cx - 4.2*s, cy + 1.8*s,
            cx + 1.2*s, cy + 2.0*s, cx + 4.6*s, cy + 4.6*s, cx + 3.6*s, cy + 5.4*s, cx + 0.4*s, cy + 2.8*s)
    elseif kind == "cam" then
        path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - 5.0*s, cy - 2.8*s, cx + 5.0*s, cy - 2.8*s, cx + 5.0*s, cy + 3.8*s, cx - 5.0*s, cy + 3.8*s,
            cx - 2.0*s, cy - 4.2*s, cx + 2.0*s, cy - 4.2*s, cx + 2.0*s, cy - 2.8*s, cx - 2.0*s, cy - 2.8*s)
    elseif kind == "mouse" then
        local hw, hh, st = 3.4*s, 4.8*s, 1.15*s
        path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - hw, cy - hh, cx + hw, cy - hh, cx + hw, cy + hh, cx - hw, cy + hh,
            cx - hw + st, cy - hh + st, cx - hw + st, cy + hh - st, cx + hw - st, cy + hh - st, cx + hw - st, cy - hh + st,
            cx - 0.55*s, cy - 2.9*s, cx + 0.55*s, cy - 2.9*s, cx + 0.55*s, cy - 0.8*s, cx - 0.55*s, cy - 0.8*s)
    else
        path = string.format("m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
            cx - 4.6*s, cy - 3.2*s, cx + 4.6*s, cy - 3.2*s, cx + 4.6*s, cy - 1.6*s, cx - 4.6*s, cy - 1.6*s,
            cx - 4.6*s, cy + 1.6*s, cx + 4.6*s, cy + 1.6*s, cx + 4.6*s, cy + 3.2*s, cx - 4.6*s, cy + 3.2*s)
    end
    return string.format([[{\an7\pos(0,0)%s\p1\bord0\shad0\1c&H%s&\1a&H%s&}%s{\p0}]], clip or "", col, alpha_hex, path)
end
local function action_icon_kind(sec_num, desc)
    local d = tostring(desc or ""):lower()
    if sec_num == "05" or d:find("click") or d:find("scroll") then return "mouse"
    elseif d:find("chapter") then return "chapter" elseif d:find("frame") then return "frame" elseif d:find("speed") then return "speed" elseif d:find("playlist") then return "playlist" elseif d:find("loop") then return "loop" elseif d:find("seek") then return "seek"
    elseif d:find("play") then return "play"
    elseif d:find("mute") then return "mute" elseif d:find("volume") then return "vol"
    elseif d:find("audio") then return "aud"
    elseif d:find("subtitle") then return "sub"
    elseif d:find("fullscreen") then return "full" elseif d:find("zoom") then return "zoom"
    elseif d:find("screenshot") then return "cam"
    elseif d:find("trash") then return "trash" elseif d:find("quit") then return "power" else return "ui" end
end
local render, close_cs, toggle_cs, anim_cs
render = function()
    if anim_t <= 0.001 and not is_open then ui.data = ""; ui:update(); return end
    local w, h = mp.get_osd_size(); if not w or not h or w <= 0 or h <= 0 then return end
    local sc, p = get_scale(w, h), ease_out(anim_t)
    local cw, ch = math.floor(w * 0.85), math.floor(h * 0.85)
    local cx, cy = math.floor((w - cw) * 0.5), math.floor((h - ch) * 0.5)
    local parts = {
        string.format([[{\an7\pos(0,0)\p1\bord0\shad0\1c&H000000&\1a&H%s&}m 0 0 l %d 0 %d %d 0 %d c{\p0}]], sa("D9", p), w, w, h, h),
        string.format([[{\an7\pos(%d,%d)\p1\bord1.3\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]], cx, cy, mat_c.bord, sa("85", p), mat_c.bg, sa("26", p), rrect(cw, ch, 16 * sc)),
    }
    local pad_x, hdr_h = 24 * sc, 54 * sc
    local hy = cy + hdr_h * 0.54
    local bw, bh = 184 * sc, 28 * sc
    local bx = cx + (cw - bw) * 0.5
    parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)\p1\bord1.1\shad0\3c&H0AD6FF&\3a&H%s&\1c&H0AD6FF&\1a&H%s&}%s{\p0}]], bx, hy - bh * 0.5, sa("55", p), sa("E2", p), rrect(bw, bh, 8 * sc))
    parts[#parts + 1] = draw_cs_icon("ui", bx + 16 * sc, hy, sc * 0.9, "0AD6FF", sa("00", p), "")
    parts[#parts + 1] = string.format([[{\an5\pos(%.2f,%.2f)\fn%s\fs%d\b1\fsp1.2\bord0\shad0\1c&HFFFFFF&\1a&H%s&}OVERDRIVE CHEATSHEET]], bx + bw * 0.5 + 8 * sc, hy, TEXT_FONT, math.floor(11.5 * sc + 0.5), sa("00", p))
    parts[#parts + 1] = string.format([[{\an6\pos(%.2f,%.2f)\fn%s\fs%d\b0\bord0\shad0\1c&HD4D4D4&\1a&H%s&}Press K or ESC to close]], cx + cw - pad_x, hy, TEXT_FONT, math.floor(10.8 * sc + 0.5), sa("48", p))

    local list_y, list_bot = cy + hdr_h + 4 * sc, cy + ch - 16 * sc
    local view_h = list_bot - list_y
    local sec_hdr_h, col_hdr_h, row_h, sec_gap = 26 * sc, 18 * sc, 23 * sc, 14 * sc
    local total_h = 0
    for _, sec in ipairs(SECTIONS) do
        local rows_n = math.ceil(#sec.items / 2)
        total_h = total_h + sec_hdr_h + col_hdr_h + rows_n * row_h + sec_gap
    end
    local max_s = math.max(0, total_h - view_h)
    scroll_y = clamp(scroll_y, 0, max_s); target_scroll = clamp(target_scroll, 0, max_s)

    local y = list_y - scroll_y
    local inner_w = cw - pad_x * 2
    local col_w = (inner_w - 22 * sc) * 0.5
    local act_off = math.min(col_w * 0.44, 155 * sc)
    local clip = string.format([[\clip(%d,%d,%d,%d)]], math.floor(cx + 8), math.floor(list_y), math.floor(cx + cw - 8), math.floor(list_bot))

    for _, sec in ipairs(SECTIONS) do
        if y + sec_hdr_h >= list_y - 10 and y <= list_bot + 10 then
            local sy = y + sec_hdr_h * 0.5
            local nbw, nbh = 24 * sc, 18 * sc
            parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)%s\p1\bord1.0\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]], cx + pad_x, sy - nbh * 0.5, clip, sec.col, sa("40", p), sec.col, sa("CC", p), rrect(nbw, nbh, 5 * sc))
            parts[#parts + 1] = string.format([[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]], cx + pad_x + nbw * 0.5, sy, clip, TEXT_FONT, math.floor(10.5 * sc + 0.5), sa("00", p), sec.num)
            local sec_ik = (sec.num == "01" and "play") or (sec.num == "02" and "aud") or (sec.num == "03" and "sub") or (sec.num == "05" and "mouse") or "ui"
            parts[#parts + 1] = draw_cs_icon(sec_ik, cx + pad_x + nbw + 13 * sc, sy, sc * 0.95, sec.col, sa("00", p), clip)
            parts[#parts + 1] = string.format([[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\fsp0.9\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]], cx + pad_x + nbw + 26 * sc, sy, clip, TEXT_FONT, math.floor(12.2 * sc + 0.5), sa("05", p), esc(sec.title))
            local lx = cx + pad_x + nbw + 38 * sc + #sec.title * 7.8 * sc
            if lx < cx + cw - pad_x - 20 then
                parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)%s\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}m 0 0 l %.2f 0 %.2f 1.0 0 1.0 c{\p0}]], lx, sy, clip, sa("CC", p), cx + cw - pad_x - lx, cx + cw - pad_x - lx)
            end
        end
        y = y + sec_hdr_h
        if y + col_hdr_h >= list_y - 10 and y <= list_bot + 10 then
            local chy = y + col_hdr_h * 0.45
            local hfs = math.floor(9.4 * sc + 0.5)
            for c = 0, 1 do
                local bx0 = cx + pad_x + c * (col_w + 22 * sc)
                parts[#parts + 1] = string.format([[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\fsp0.8\bord0\shad0\1c&HD4D4D4&\1a&H%s&}COMBINATION]], bx0, chy, clip, TEXT_FONT, hfs, sa("65", p))
                parts[#parts + 1] = string.format([[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\fsp0.8\bord0\shad0\1c&HD4D4D4&\1a&H%s&}ACTION]], bx0 + act_off, chy, clip, TEXT_FONT, hfs, sa("65", p))
            end
        end
        y = y + col_hdr_h
        local rows_n = math.ceil(#sec.items / 2)
        for r = 1, rows_n do
            if y + row_h >= list_y - 10 and y <= list_bot + 10 then
                local ry = y + row_h * 0.5
                local div_x = cx + pad_x + col_w + 11 * sc
                parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)%s\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}m 0 0 l 1.0 0 1.0 %.2f 0 %.2f c{\p0}]], div_x, y + 2 * sc, clip, sa("DC", p), row_h - 4 * sc, row_h - 4 * sc)
                for c = 0, 1 do
                    local idx = r + c * rows_n
                    local it = sec.items[idx]
                    if it then
                        local bx0 = cx + pad_x + c * (col_w + 22 * sc)
                        local kw = math.min(act_off - 10 * sc, math.max(30 * sc, (#it[1] * 6.5 + 14) * sc))
                        local kh = 17 * sc
                        parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)%s\p1\bord0.9\shad0\3c&HD4D4D4&\3a&H%s&\1c&HFFFFFF&\1a&H%s&}%s{\p0}]], bx0, ry - kh * 0.5, clip, sa("92", p), sa("EA", p), rrect(kw, kh, 4.5 * sc))
                        parts[#parts + 1] = string.format([[{\an5\pos(%.2f,%.2f)%s\fn%s\fs%d\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]], bx0 + kw * 0.5, ry, clip, TEXT_FONT, math.floor(9.6 * sc + 0.5), sa("05", p), esc(it[1]))
                        local dx = bx0 + act_off
                        parts[#parts + 1] = draw_cs_icon(action_icon_kind(sec.num, it[2]), dx + 3 * sc, ry, sc * 0.76, sec.col, sa("10", p), clip)
                        parts[#parts + 1] = string.format([[{\an4\pos(%.2f,%.2f)%s\fn%s\fs%d\b0\bord0\shad0\1c&HE5E5E5&\1a&H%s&}%s]], dx + 14 * sc, ry, clip, TEXT_FONT, math.floor(11.0 * sc + 0.5), sa("12", p), esc(it[2]))
                    end
                end
            end
            y = y + row_h
        end
        y = y + sec_gap
    end
        if max_s > 0 then
        local sb_w = 4 * sc
        local sb_x = cx + cw - 11 * sc
        local sb_h = view_h - 8 * sc
        local sb_y = list_y + 4 * sc
        local thumb_h = math.max(28 * sc, sb_h * (view_h / total_h))
        local thumb_y = sb_y + (sb_h - thumb_h) * (scroll_y / max_s)
        parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s{\p0}]], sb_x, sb_y, sa("E6", p), rrect(sb_w, sb_h, sb_w * 0.5))
        parts[#parts + 1] = string.format([[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s{\p0}]], sb_x, thumb_y, sa("72", p), rrect(sb_w, thumb_h, sb_w * 0.5))
    end
    ui.res_x, ui.res_y, ui.data = w, h, table.concat(parts, "\n"); ui:update()
end

local function scroll_cs(d) target_scroll = target_scroll + d; render(); anim_cs() end
local function sync_cs_keys(on)
    if on and not key_bound then
        mp.add_forced_key_binding("MBTN_LEFT_DBL", "cs-dbl", function() end)
        mp.add_forced_key_binding("ESC", "cs-esc", close_cs)
        mp.add_forced_key_binding("k", "cs-k", close_cs)
        mp.add_forced_key_binding("UP", "cs-up", function(ev) local e = type(ev)=="table" and ev.event or "press"; if e=="down" or e=="repeat" or e=="press" then scroll_cs(-55) end end, { complex = true })
        mp.add_forced_key_binding("DOWN", "cs-down", function(ev) local e = type(ev)=="table" and ev.event or "press"; if e=="down" or e=="repeat" or e=="press" then scroll_cs(55) end end, { complex = true })
        mp.add_forced_key_binding("PGUP", "cs-pgup", function() scroll_cs(-220) end)
        mp.add_forced_key_binding("PGDWN", "cs-pgdn", function() scroll_cs(220) end)
        mp.add_forced_key_binding("HOME", "cs-home", function() scroll_cs(-9999) end)
        mp.add_forced_key_binding("END", "cs-end", function() scroll_cs(9999) end)
        mp.add_forced_key_binding("WHEEL_UP", "cs-wup", function() scroll_cs(-70) end)
        mp.add_forced_key_binding("WHEEL_DOWN", "cs-wdown", function() scroll_cs(70) end)
        mp.add_forced_key_binding("AXIS_UP", "cs-aup", function(ev) scroll_cs(-90 * ((type(ev)=="table" and tonumber(ev.scale)) or 1)) end, { complex = true })
        mp.add_forced_key_binding("AXIS_DOWN", "cs-adown", function(ev) scroll_cs(90 * ((type(ev)=="table" and tonumber(ev.scale)) or 1)) end, { complex = true })
        mp.add_forced_key_binding("MBTN_LEFT", "cs-click", function() local mx, my = mp.get_mouse_pos(); local w, h = mp.get_osd_size(); if mx and my and w and h then local cw, ch = w*0.85, h*0.85; local cx, cy = (w-cw)*0.5, (h-ch)*0.5; if mx < cx or mx > cx+cw or my < cy or my > cy+ch then close_cs() end end end)
        key_bound = true
    elseif not on and key_bound then
        for _, n in ipairs({ "cs-dbl", "cs-esc", "cs-k", "cs-up", "cs-down", "cs-pgup", "cs-pgdn", "cs-home", "cs-end", "cs-wup", "cs-wdown", "cs-aup", "cs-adown", "cs-click" }) do mp.remove_key_binding(n) end
        key_bound = false
    end
end
anim_cs = function()
    if anim_timer then return end
    local last = mp.get_time()
    anim_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
        local now = mp.get_time(); local dt = now - last; last = now
        local tgt = is_open and 1.0 or 0.0
        anim_t = (anim_t < tgt) and math.min(tgt, anim_t + dt / ANIM_DUR) or math.max(tgt, anim_t - dt / ANIM_DUR)
        scroll_y = scroll_y + (target_scroll - scroll_y) * (1 - math.exp(-dt * 24))
        if math.abs(anim_t - tgt) <= 0.002 and math.abs(target_scroll - scroll_y) <= 0.2 then
            anim_t = tgt; scroll_y = target_scroll; anim_timer:kill(); anim_timer = nil
            if not is_open then mp.set_property_bool("user-data/menu-open", false); sync_cs_keys(false) end
        end
        render()
    end)
end
close_cs = function() is_open = false; anim_cs() end
toggle_cs = function()
    if is_open then close_cs() else
        is_open = true; mp.set_property_bool("user-data/menu-open", true); scroll_y = 0; target_scroll = 0; sync_cs_keys(true); anim_cs()
    end
end
mp.add_forced_key_binding("k", "toggle-cheatsheet", toggle_cs)
mp.observe_property("user-data/matugen-theme", "bool", function() sync_mat_hud(true); if is_open then render() end end)
mp.observe_property("osd-dimensions", "native", render)
