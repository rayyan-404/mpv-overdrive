local mp = require 'mp'

-- ASS alignment codes (numpad layout): 7 8 9 / 4 5 6 / 1 2 3
local positions = {
    { name = "top left corner",     an = 7 },
    { name = "top middle",          an = 8 },
    { name = "top right corner",    an = 9 },
    { name = "bottom left corner",  an = 1 },
    { name = "bottom middle",       an = 2 },
    { name = "bottom right corner", an = 3 },
}

local font_sizes = { 14, 18, 24, 32, 40, 48, 60 }
local font_index = 4 -- starts at 32

local state = 0 -- 0 = off, 1..6 = positions index
local timer = nil
local overlay = mp.create_osd_overlay("ass-events")
overlay.z = 20

local function render_clock()
    local pos = positions[state]
    local time_str = os.date("%H:%M")
    overlay.data = string.format(
        "{\\an%d\\fs%d\\bord2\\fn%s} %s ",
        pos.an, font_sizes[font_index], "JetBrainsMono Nerd Font", time_str
    )
    overlay:update()
end

function cycle_font_size()
    font_index = font_index + 1
    if font_index > #font_sizes then
        font_index = 1
    end
    if state ~= 0 then
        render_clock()
    end
    mp.osd_message(string.format("Live Clock Font Size: %dpx", font_sizes[font_index]), 1)
end

local function start_clock()
    render_clock()
    timer = mp.add_periodic_timer(1, render_clock)
end

function toggle_live_clock()
    if timer then
        timer:kill()
        timer = nil
    end

    state = state + 1
    if state > #positions then
        state = 0
    end

    if state == 0 then
        overlay:remove()
        mp.osd_message("󰅖 Live Time OSD Deactivated", 1.5)
    else
        start_clock()
    end
end

mp.add_forced_key_binding("ctrl+t", "toggle_live_clock", toggle_live_clock)
mp.add_forced_key_binding("ctrl+shift+t", "cycle_font_size", cycle_font_size)