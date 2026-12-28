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

local HW_BACKENDS = {
    { label = "VULKAN",     value = "vulkan" },
    { label = "NVDEC-COPY", value = "nvdec-copy" },
    { label = "VAAPI",      value = "vaapi" },
}

local SHADER_PRESETS = {
    { label = "SHADERS: OFF", value = "" },
    { label = "ANIME4K",      value = "~~/shaders/Anime4K_Restore_CNN_M.glsl:~~/shaders/Anime4K_Upscale_CNN_x2_M.glsl" },
    { label = "ARTCNN",       value = "~~/shaders/ArtCNN_C4F32.glsl" },
    { label = "CINEMACLEAN",  value = "~~/shaders/SSimSuperRes.glsl:~~/shaders/KrigBilateral.glsl" },
}

local ui = mp.create_osd_overlay("ass-events")
ui.z = 10

local ui_alpha, target_alpha = 0.0, 0.0
local hide_timer, hover_timer, fade_timer, click_timer = nil, nil, nil, nil

local hovered_zone, hovered_sub, click_bound = nil, nil, false
local hp1, hp2, hp3, hp4, hp5, hp6, hp7 = 0, 0, 0, 0, 0, 0, 0; exp_mode, exp_be, exp_sh = 0.0, 0.0, 0.0; hovered_sub = nil
local ca1, ca2, ca3, ca4, ca5, ca6, ca7 = nil, nil, nil, nil, nil, nil, nil
local clicked_sub = nil

local last_hover_tick, last_fade_tick = nil, nil
local selected_backend_idx, is_hw_active, active_shader_idx = 1, true, 1
local show_info_pill = true

local render

local function clamp(v, lo, hi)
    return math.max(lo, math.min(hi, v))
end

local function lerp(a, b, t)
    return a + (b - a) * t
end

local function ease_out(t)
    local u = 1 - clamp(t, 0, 1)
    return 1 - u * u * u
end

local function ease_in_out(t)
    t = clamp(t, 0, 1)
    if t < 0.5 then
        return 4 * t * t * t
    end
    local f = -2 * t + 2
    return 1 - (f * f * f) / 2
end

local function press_curve(t)
    return math.sin(math.pow(clamp(t, 0, 1), 0.75) * math.pi)
end

local function get_scale(w, h)
    return clamp(math.min(w / 1280, h / 720), 0.70, 1.45) * 1.25
end

local function scale_ass_alpha(hex_alpha)
    local base_a = tonumber(hex_alpha or "00", 16) or 0
    local opacity = (1.0 - base_a / 255.0) * ease_in_out(ui_alpha)
    return string.format("%02X", math.floor(255 * (1.0 - clamp(opacity, 0.0, 1.0)) + 0.5))
end

local function sync_hwdec_state()
    local hw_cfg = mp.get_property("hwdec", "no") or "no"
    local hw_cur = mp.get_property("hwdec-current", "") or ""
    if hw_cfg == "no" or hw_cfg == "" then
        is_hw_active = false
    else
        is_hw_active = true
        local check = (hw_cur ~= "" and hw_cur ~= "no") and hw_cur or hw_cfg
        for i, item in ipairs(HW_BACKENDS) do
            if check == item.value then
                selected_backend_idx = i
                break
            end
        end
    end
end

local function sync_shader_state()
    local list = mp.get_property_native("glsl-shaders") or {}; local cur = table.concat(list, ":")
    if cur == "" then
        active_shader_idx = 1
        return
    end
    for i = 2, #SHADER_PRESETS do
        if cur == SHADER_PRESETS[i].value then
            active_shader_idx = i
            return
        end
    end
    active_shader_idx = 1
end

local function stadium_path(w, h)
    local r = h * 0.5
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

local function draw_inner_badge(x, y, w, h, hover_t, press_s)
    local t = ease_out(hover_t or 0)
    local s = press_s or 1.0
    local sw, sh = w * s, h * s
    local sx, sy = x + (w - sw) * 0.5, y + (h - sh) * 0.5
    local c_val = math.floor(lerp(24, 145, t))
    local fill_color = string.format("%02X%02X%02X", c_val, c_val, c_val)
    local fill_alpha = string.format("%02X", math.floor(lerp(0x78, 0x52, t)))
    return string.format(
        [[{\an7\pos(%.2f,%.2f)\p1\bord0\shad0\1c&H%s&\1a&H%s&}%s{\p0}]],
        sx, sy, fill_color, scale_ass_alpha(fill_alpha), stadium_path(sw, sh)
    )
end

local function draw_win_btn_hover(cx, cy, slot_w, h, hover_t, press_s, is_close)
    local t = ease_out(hover_t or 0)
    if t <= 0.01 then
        return ""
    end

    local pad = math.max(3, h * 0.11)
    local d = (h - pad * 2) * lerp(0.82, 1.06, t) * (press_s or 1.0)
    local x = cx - d * 0.5
    local y = cy - d * 0.5

    local fill_color
    if is_close then
        local rb = math.floor(lerp(24, 0x4D, t))
        local g  = math.floor(lerp(24, 0x48, t))
        local rr = math.floor(lerp(24, 0xE5, t))
        fill_color = string.format("%02X%02X%02X", rb, g, rr)
    else
        local c_val = math.floor(lerp(24, 145, t))
        fill_color = string.format("%02X%02X%02X", c_val, c_val, c_val)
    end

    local bord = math.max(1.1, d * 0.032)
    local ring_alpha = math.floor(lerp(0xFF, 0x65, t))
    local alpha_val = math.floor(lerp(0xFF, is_close and 0x38 or 0x56, t))
    return string.format(
        [[{\an7\pos(%.2f,%.2f)\p1\bord%.2f\shad0\3c&H%s&\3a&H%s&\1c&H%s&\1a&H%s&}%s{\p0}]],
        x, y, bord, mat_c.bord, scale_ass_alpha(string.format("%02X", ring_alpha)), fill_color, scale_ass_alpha(string.format("%02X", alpha_val)), stadium_path(d, d)
    )
end

local function draw_label(cx, cy, text, font_size, is_dim, press_s)
    local sc = (press_s or 1.0) * 100
    return string.format(
        [[{\an5\pos(%.2f,%.2f)\fn%s\fs%d\fscx%.1f\fscy%.1f\b1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s]],
        cx, cy, TEXT_FONT, font_size, sc, sc, scale_ass_alpha(is_dim and "45" or "00"), text
    )
end

local function vec_icon(path_str)
    return string.format(
        [[{\an7\pos(0,0)\p1\bord0\shad0\1c&HFFFFFF&\1a&H%s&}%s{\p0}]],
        scale_ass_alpha("00"), path_str
    )
end

local function draw_min_icon(cx, cy, s)
    local hw, hh = 5.5 * s, 1.0 * s
    return vec_icon(string.format(
        "m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
        cx - hw, cy - hh, cx + hw, cy - hh, cx + hw, cy + hh, cx - hw, cy + hh
    ))
end

local function draw_max_icon(cx, cy, s)
    local hw, t = 5.0 * s, 1.75 * s
    local ihw = hw - t
    local outer = string.format(
        "m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
        cx - hw, cy - hw, cx + hw, cy - hw, cx + hw, cy + hw, cx - hw, cy + hw
    )
    local inner = string.format(
        "m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
        cx - ihw, cy - ihw, cx - ihw, cy + ihw, cx + ihw, cy + ihw, cx + ihw, cy - ihw
    )
    return vec_icon(outer .. " " .. inner)
end

local function draw_close_icon(cx, cy, s)
    local d, t = 4.8 * s, 1.15 * s
    local stroke1 = string.format(
        "m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
        cx - d + t, cy - d - t, cx + d + t, cy + d - t, cx + d - t, cy + d + t, cx - d - t, cy - d + t
    )
    local stroke2 = string.format(
        "m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c",
        cx + d + t, cy - d + t, cx - d + t, cy + d + t, cx - d - t, cy + d - t, cx + d - t, cy - d - t
    )
    return vec_icon(stroke1 .. " " .. stroke2)
end

local function draw_pip_icon(cx, cy, s)
    local r = 1.75 * s
    local gap = 4.6 * s
    local k = 0.5522848 * r
    local function dot(dx, dy)
        local x, y = cx + dx, cy + dy
        return string.format(
            "m %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f c",
            x, y - r,
            x + k, y - r, x + r, y - k, x + r, y,
            x + r, y + k, x + k, y + r, x, y + r,
            x - k, y + r, x - r, y + k, x - r, y,
            x - r, y - k, x - k, y - r, x, y - r
        )
    end
    return vec_icon(dot(0, -gap) .. " " .. dot(0, 0) .. " " .. dot(0, gap))
end

local function get_info_txt() local sh=SHADER_PRESETS[active_shader_idx].label; if not sh:find("SHADERS:") then sh="SHADERS: "..sh end; return is_hw_active and ("HW  \194\183  "..HW_BACKENDS[selected_backend_idx].label.."  \194\183  "..sh) or ("SW  \194\183  "..sh) end
local function compute_layout(w, scale)
    local x0, y0, h, gap, pad = MARGIN_X * scale, MARGIN_Y * scale, PILL_HEIGHT * scale, PILL_GAP * scale, 4 * scale
    local info_txt = get_info_txt()
    local p1_w = math.max(84, #info_txt * 6.3 + 22) * scale
    local btn_slot = 34 * scale
    local win_w = btn_slot * 2 + pad * 2
    local win_x = w - x0 - win_w
    local pip_d = h
    return {
        h = h, y0 = y0, pad = pad, p1_x = x0, p1_w = p1_w, info_txt = info_txt,
        win_x = win_x, win_w = win_w, btn_slot = btn_slot, pip_x = win_x - gap - pip_d, pip_d = pip_d,
        z4_cx = win_x + pad + btn_slot * 0.5, z6_cx = win_x + pad + btn_slot * 1.5,
    }
end
local function stop_hover_animation()
    if hover_timer then hover_timer:kill(); hover_timer = nil end
    last_hover_tick = nil
end

local function stop_click_animation()
    if click_timer then click_timer:kill(); click_timer = nil end
    ca1, ca2, ca3, ca4, ca5, ca6, ca7 = nil, nil, nil, nil, nil, nil, nil
end

local function trigger_click_anim(zone)
    local now = mp.get_time()
    if zone == 1 then ca1 = now
    elseif zone == 4 then ca4 = now
    elseif zone == 5 then ca5 = now
    elseif zone == 6 then ca6 = now
    elseif zone == 7 then ca7 = now
    end
    if click_timer then return end
    click_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
        local t, active = mp.get_time(), false
        if ca1 and t - ca1 >= CLICK_DURATION then ca1 = nil elseif ca1 then active = true end
        if ca2 and t - ca2 >= CLICK_DURATION then ca2 = nil elseif ca2 then active = true end
        if ca3 and t - ca3 >= CLICK_DURATION then ca3 = nil elseif ca3 then active = true end
        if ca4 and t - ca4 >= CLICK_DURATION then ca4 = nil elseif ca4 then active = true end
        if ca5 and t - ca5 >= CLICK_DURATION then ca5 = nil elseif ca5 then active = true end
        if ca6 and t - ca6 >= CLICK_DURATION then ca6 = nil elseif ca6 then active = true end
        if ca7 and t - ca7 >= CLICK_DURATION then ca7 = nil elseif ca7 then active = true end
        if not active then stop_click_animation() end
        render()
    end)
end

local function ensure_hover_animation()
    if hover_timer then return end
    last_hover_tick = mp.get_time()
    hover_timer = mp.add_periodic_timer(FRAME_INTERVAL, function()
        local now = mp.get_time()
        local dt = now - (last_hover_tick or now)
        last_hover_tick = now
        local step = dt / HOVER_DURATION
        local function step_hp(cur, idx)
            local tgt = (hovered_zone == idx) and 1 or 0
            if cur < tgt then return math.min(tgt, cur + step), true
            elseif cur > tgt then return math.max(tgt, cur - step), true end
            return cur, false
        end
        local a1, a2, a3, a4, a5, a6, a7
        hp1, a1 = step_hp(hp1, 1); hp2, a2 = step_hp(hp2, 2); hp3, a3 = step_hp(hp3, 3)
        hp4, a4 = step_hp(hp4, 4); hp5, a5 = step_hp(hp5, 5); hp6, a6 = step_hp(hp6, 6); hp7, a7 = step_hp(hp7, 7)
        local es = dt / 0.22
        local function sexp(v, idx) local tgt = (hovered_zone == idx) and 1 or 0; return (v < tgt) and math.min(tgt, v + es) or math.max(tgt, v - es), (v ~= tgt) end
        local e1, e2, e3; exp_mode, e1 = sexp(exp_mode, 1); exp_be, e2 = sexp(exp_be, 2); exp_sh, e3 = sexp(exp_sh, 3)
        if not (a1 or a2 or a3 or a4 or a5 or a6 or a7 or e1 or e2 or e3) then stop_hover_animation() end
        render()
    end)
end

render = function()
    if ui_alpha <= 0.001 then ui.data = ""; ui:update(); return end
    local w, h = mp.get_osd_size()
    if not w or not h or w <= 0 or h <= 0 then return end
    local scale = get_scale(w, h)
    local geo = compute_layout(w, scale)
    local now = mp.get_time()

    local ct1 = ca1 and clamp((now - ca1) / CLICK_DURATION, 0, 1) or 0
    local ct2 = ca2 and clamp((now - ca2) / CLICK_DURATION, 0, 1) or 0
    local ct3 = ca3 and clamp((now - ca3) / CLICK_DURATION, 0, 1) or 0
    local ct4 = ca4 and clamp((now - ca4) / CLICK_DURATION, 0, 1) or 0
    local ct5 = ca5 and clamp((now - ca5) / CLICK_DURATION, 0, 1) or 0
    local ct6 = ca6 and clamp((now - ca6) / CLICK_DURATION, 0, 1) or 0
    local ct7 = ca7 and clamp((now - ca7) / CLICK_DURATION, 0, 1) or 0

    local s1 = 1.0 - 0.085 * press_curve(ct1)
    local s2 = 1.0 - 0.075 * press_curve(ct2)
    local s3 = 1.0 - 0.075 * press_curve(ct3)
    local ps4 = 1.0 - 0.095 * press_curve(ct4)
    local ps5 = 1.0 - 0.095 * press_curve(ct5)
    local ps6 = 1.0 - 0.095 * press_curve(ct6)
    local ts1 = s1 * lerp(1.0, 1.08, ease_out(hp1))
    local s4 = scale * ps4 * lerp(1.0, 1.12, ease_out(hp4))
    local s5 = scale * ps5
    local s6 = scale * ps6 * lerp(1.0, 1.12, ease_out(hp6))
    local ps7 = 1.0 - 0.085 * press_curve(ct7)
    local s7 = scale * ps7 * lerp(1.0, 1.12, ease_out(hp7))

    local fs = math.floor(14 * scale + 0.5)
    local cy = geo.y0 + geo.h * 0.5

    local output={show_info_pill and draw_pill_bg(geo.p1_x,geo.y0,geo.p1_w,geo.h,hp1,s1) or "",show_info_pill and draw_label(geo.p1_x+geo.p1_w*0.5,cy,geo.info_txt,math.floor(13*scale+0.5),false,ts1) or "",draw_pill_bg(geo.win_x,geo.y0,geo.win_w,geo.h,0,1.0),draw_win_btn_hover(geo.z4_cx,cy,geo.btn_slot,geo.h,hp4,ps4,false),draw_win_btn_hover(geo.z6_cx,cy,geo.btn_slot,geo.h,hp6,ps6,true),draw_min_icon(geo.z4_cx,cy,s4),draw_close_icon(geo.z6_cx,cy,s6),draw_pill_bg(geo.pip_x,geo.y0,geo.pip_d,geo.h,hp7,ps7),draw_pip_icon(geo.pip_x+geo.pip_d*0.5,cy,s7)}
    ui.res_x, ui.res_y = w, h
    ui.data = table.concat(output, "\n")
    ui:update()
end

local handle_click

local function sync_click_binding(active)
    if active and not click_bound then
        mp.add_forced_key_binding("MBTN_LEFT", "top-bar-click", function() handle_click(false) end)
        mp.add_forced_key_binding("MBTN_RIGHT", "top-bar-rclick", function() handle_click(true) end)
        click_bound = true
    elseif not active and click_bound then
        mp.remove_key_binding("top-bar-click")
        mp.remove_key_binding("top-bar-rclick")
        click_bound = false
    end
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
        if ui_alpha < target_alpha then ui_alpha = math.min(target_alpha, ui_alpha + step)
        elseif ui_alpha > target_alpha then ui_alpha = math.max(target_alpha, ui_alpha - step) end
        if ui_alpha <= 0.001 and target_alpha == 0.0 then
            ui_alpha, hovered_zone = 0.0, nil
            sync_click_binding(false)
            hp1, hp2, hp3, hp4, hp5, hp6, hp7 = 0, 0, 0, 0, 0, 0, 0
            stop_hover_animation(); stop_click_animation()
            stop_fade_animation()
        elseif math.abs(ui_alpha - target_alpha) <= 0.001 then
            ui_alpha = target_alpha
            stop_fade_animation()
        end
        render()
    end)
end

local function hide_controls() target_alpha = 0.0; ensure_fade_animation() end
local function schedule_hide()
    if hide_timer then hide_timer:kill() end
    hide_timer = mp.add_timeout(HIDE_DELAY, hide_controls)
end
local function show_controls()
    if mp.get_property_bool("user-data/menu-open", false) then return end
    target_alpha = 1.0
    if ui_alpha ~= target_alpha then ensure_fade_animation() else render() end
    schedule_hide()
end

local function hit_test(mx,my,w,scale) local geo=compute_layout(w,scale); if my<geo.y0 or my>geo.y0+geo.h then return nil,nil end; if show_info_pill and mx>=geo.p1_x and mx<=geo.p1_x+geo.p1_w then return 1,nil end; if mx>=geo.pip_x and mx<=geo.pip_x+geo.pip_d then return 7,nil end; if mx>=geo.win_x and mx<=geo.win_x+geo.win_w then return (mx < geo.win_x + geo.win_w * 0.5) and 4 or 6, nil end; return nil,nil end
local function on_mouse_move()
    if mp.get_property_bool("user-data/menu-open", false) then return end
    local mx, my = mp.get_mouse_pos()
    local w, h = mp.get_osd_size()
    if mx and my and w and h and w > 0 and h > 0 then
        local found, sub = hit_test(mx, my, w, get_scale(w, h))
        if found ~= hovered_zone or sub ~= hovered_sub then
            hovered_zone, hovered_sub = found, sub
            sync_click_binding(found ~= nil)
            ensure_hover_animation()
        end
    end
    if target_alpha < 1.0 then
        show_controls()
    else
        schedule_hide()
    end
end

handle_click = function(reverse)
    if mp.get_property_bool("user-data/menu-open", false) then return end
    local mx, my = mp.get_mouse_pos()
    local w, h = mp.get_osd_size()
    if not mx or not my or not w or not h or w <= 0 or h <= 0 then return end
    if target_alpha <= 0.5 then show_controls(); return end
    local zone, sub = hit_test(mx, my, w, get_scale(w, h))
    if not zone then schedule_hide(); return end
    local delta = reverse and -1 or 1
    if zone == 1 then
        trigger_click_anim(1)
        mp.commandv("script-message", "toggle-more-menu", "video")
    elseif zone == 4 then
        trigger_click_anim(4)
        mp.set_property_bool("window-minimized", true)
    elseif zone == 5 then
        trigger_click_anim(5)
        mp.commandv("cycle", "fullscreen")
    elseif zone == 6 then
        trigger_click_anim(6)
        mp.add_timeout(0.09, function() mp.commandv("quit") end)
    elseif zone == 7 then
        trigger_click_anim(7); mp.commandv("script-message", "toggle-more-menu")
    end
    render()
    schedule_hide()
end

mp.observe_property("hwdec-current", "string", function() sync_hwdec_state(); render() end)
mp.observe_property("hwdec", "string", function() sync_hwdec_state(); render() end)
mp.observe_property("glsl-shaders", "string", function() sync_shader_state(); render() end)
local _lt = 0; mp.observe_property("mouse-pos", "native", function(_, pos) if mp.get_property_bool("user-data/menu-open", false) or not pos or not pos.x then return end; local n = mp.get_time(); if n - _lt < 0.016 then return end; _lt = n; on_mouse_move() end)
mp.observe_property("user-data/matugen-theme", "bool", function() sync_mat_hud(true); render() end)
mp.add_periodic_timer(1.5, function() if mp.get_property_bool("user-data/matugen-theme", false) then local oa = mat_c.acc; sync_mat_hud(false); if mat_c.acc ~= oa then render() end end end)
mp.observe_property("user-data/menu-open", "bool", function(_, v) if v then hovered_zone = nil; sync_click_binding(false); ui_alpha = 0.0; target_alpha = 0.0; stop_fade_animation(); render() else mp.add_timeout(0.01, show_controls) end end)
mp.observe_property("osd-dimensions", "native", render)
mp.register_event("file-loaded", function() mp.add_forced_key_binding("Ctrl+h", "toggle-top-info-pill", function() show_info_pill = not show_info_pill; if not show_info_pill and hovered_zone == 1 then hovered_zone = nil end; mp.commandv("script-message", "osd-status-pill", show_info_pill and "Info Pill  \194\183  On" or "Info Pill  \194\183  Off"); render() end)
sync_hwdec_state(); sync_shader_state(); show_controls() end)
mp.register_event("video-reconfig", render)
sync_hwdec_state(); sync_shader_state(); show_controls()
