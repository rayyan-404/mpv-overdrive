local mp = require "mp"

-- Animation settings
local ZOOM_AMOUNT = 0.0704 -- approximately 5%
local ZOOM_IN_DURATION = 0.14
local ZOOM_OUT_DURATION = 0.28
local FRAME_INTERVAL = 1 / 120

local timer = nil
local started = nil
local base_zoom = nil
local start_offset = 0
local last_applied = nil

local function clamp(v, lo, hi)
    return math.max(lo, math.min(hi, v))
end

-- Quintic smootherstep: zero velocity at both ends.
local function smootherstep(t)
    t = clamp(t, 0, 1)
    return t * t * t * (t * (t * 6 - 15) + 10)
end

local function animate()
    local elapsed = mp.get_time() - started
    local zoom_offset

    if elapsed < ZOOM_IN_DURATION then
        local t = elapsed / ZOOM_IN_DURATION
        local eased = smootherstep(t)

        zoom_offset = start_offset
            + (ZOOM_AMOUNT - start_offset) * eased
    elseif elapsed < ZOOM_IN_DURATION + ZOOM_OUT_DURATION then
        local t = (elapsed - ZOOM_IN_DURATION) / ZOOM_OUT_DURATION
        local eased = smootherstep(t)

        zoom_offset = ZOOM_AMOUNT * (1 - eased)
    else
        mp.set_property_number("video-zoom", base_zoom)
        last_applied = nil
        base_zoom = nil
        started = nil

        timer:kill()
        timer = nil
        return
    end

    local value = base_zoom + zoom_offset
    mp.set_property_number("video-zoom", value)
    last_applied = value
end

local function trigger_pulse()
    local current = mp.get_property_number("video-zoom", 0) or 0

    if not timer then
        base_zoom = current
        start_offset = 0
    else
        -- Preserve manual zoom adjustments made during the animation.
        if last_applied and math.abs(current - last_applied) > 0.002 then
            base_zoom = base_zoom + (current - last_applied)
        end

        start_offset = current - base_zoom
    end

    started = mp.get_time()

    if not timer then
        timer = mp.add_periodic_timer(FRAME_INTERVAL, animate)
    end
end

local function seek_with_pulse(sec)
    mp.commandv("seek", tostring(sec), "exact")
    trigger_pulse()
    mp.commandv("script-message", "osd-seek-pill", tostring(sec))
end

-- mp.add_forced_key_binding("LEFT", "sz-left-3",
--     function() seek_with_pulse(-3) end, { repeatable = true })
-- 
-- mp.add_forced_key_binding("RIGHT", "sz-right-3",
--     function() seek_with_pulse(3) end, { repeatable = true })
-- 
-- mp.add_forced_key_binding("a", "sz-a-10",
--     function() seek_with_pulse(-10) end, { repeatable = true })
-- 
-- mp.add_forced_key_binding("d", "sz-d-10",
--     function() seek_with_pulse(10) end, { repeatable = true })
-- 
-- mp.add_forced_key_binding("A", "sz-A-10",
--     function() seek_with_pulse(-10) end, { repeatable = true })
-- 
-- mp.add_forced_key_binding("D", "sz-D-10",
--     function() seek_with_pulse(10) end, { repeatable = true })

mp.register_script_message("seek-zoom-pulse", trigger_pulse)

mp.register_event("shutdown", function()
    if timer then
        timer:kill()
        timer = nil
    end
    if base_zoom ~= nil then
        mp.set_property_number("video-zoom", base_zoom)
    end
end)
