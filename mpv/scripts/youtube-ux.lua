-- YouTube-like interaction and visual feedback overlays for mpv:
--   * Hold left mouse button on video (>= 0.28s) for temporary 2x playback speed
--   * Center Play / Pause / Mute bezel badge
--   * Left / Right seek accumulation pill (« 10s / 10s »)
--   * Top-center status pill for Volume and 2x speed

local mp = require("mp")
local assdraw = require("mp.assdraw")

local overlay = mp.create_osd_overlay("ass-events")
overlay.z = 500

local READY_DELAY = 0.45
local HOLD_2X_DELAY = 0.28
local FADE_DURATION = 0.45
local SEEK_DURATION = 0.65
local VOLUME_DURATION = 0.90

local ready_at = 0
local last_pause = nil
local last_mute = nil
local last_volume = nil

local hold_timer = nil
local active_2x = false
local prev_speed = 1.0

local bezel = nil      -- { kind = "play"|"pause"|"mute"|"unmute", until_t = number }
local seek_state = nil -- { amount = number, until_t = number }
local pill_state = nil -- { text = string, until_t = number, sticky = bool }

local function get_canvas()
    local dims = mp.get_property_native("osd-dimensions")
    local h = 720
    local w = (dims and dims.h and dims.h > 0 and dims.w and dims.w > 0) and (h * dims.w / dims.h) or 1280
    return w, h
end

local function alpha_hex(opacity)
    local a = math.floor(255 - math.max(0, math.min(1, opacity)) * 255 + 0.5)
    return string.format("%02X", a)
end

local ICON_PATHS = {
    play = "m 8.5 17.2 l 8.5 6.8 17.5 12 8.5 17.2",
    pause = "m 6.5 5.5 l 10 5.5 10 18.5 6.5 18.5 6.5 5.5 m 14 5.5 l 17.5 5.5 17.5 18.5 14 18.5 14 5.5",
    mute = "m 3 9.5 l 7 9.5 11.5 5.5 11.5 18.5 7 14.5 3 14.5 3 9.5 m 14.8 9.2 l 16.2 7.8 18.2 9.8 20.2 7.8 21.6 9.2 19.6 11.2 21.6 13.2 20.2 14.6 18.2 12.6 16.2 14.6 14.8 13.2 16.8 11.2 14.8 9.2",
    unmute = "m 3 9.5 l 7 9.5 11.5 5.5 11.5 18.5 7 14.5 3 14.5 3 9.5 m 14.2 8.4 l 15.6 7.4 17 9.6 17 14.4 15.6 16.6 14.2 15.6 15.3 13.8 15.3 10.2 14.2 8.4 m 17.5 5.8 l 19 4.8 21 8.4 21 15.6 19 19.2 17.5 18.2 19.2 15 19.2 9 17.5 5.8",
}

local function scale_icon(path, ox, oy, size)
    local s = size / 24
    return (path:gsub("(%-?%d+%.?%d*)%s+(%-?%d+%.?%d*)", function(xs, ys)
        return string.format("%.2f %.2f", ox + tonumber(xs) * s, oy + tonumber(ys) * s)
    end))
end

local function draw_pill(ass, cx, cy, text, opacity, pad_x, pad_y, fs)
    local est_w = math.max(54, #text * (fs * 0.56) + pad_x * 2)
    local h = fs + pad_y * 2
    local x0, y0 = cx - est_w / 2, cy - h / 2
    local x1, y1 = cx + est_w / 2, cy + h / 2
    local bg_a = alpha_hex(0.68 * opacity)
    local fg_a = alpha_hex(opacity)

    ass:new_event()
    ass:append(string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H000000&\\1a&H%s&}", bg_a))
    ass:draw_start()
    ass:round_rect_cw(x0, y0, x1, y1, h / 2)
    ass:draw_stop()

    ass:new_event()
    ass:append(string.format(
        "{\\an5\\pos(%.1f,%.1f)\\fnInter\\fs%d\\b1\\bord0\\shad0\\1c&HFFFFFF&\\1a&H%s&}%s",
        cx, cy, fs, fg_a, text
    ))
end

local timer

local function render()
    local now = mp.get_time()
    local active = false
    local W, H = get_canvas()
    local ass = assdraw.ass_new()

    if bezel then
        local rem = bezel.until_t - now
        if rem <= 0 then
            bezel = nil
        else
            active = true
            local t = 1 - (rem / FADE_DURATION)
            local opacity = math.max(0, 1 - t * t)
            local radius = 34 + t * 8
            local cx, cy = W / 2, H / 2
            local bg_a = alpha_hex(0.58 * opacity)
            local fg_a = alpha_hex(opacity)

            ass:new_event()
            ass:append(string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H000000&\\1a&H%s&}", bg_a))
            ass:draw_start()
            ass:round_rect_cw(cx - radius, cy - radius, cx + radius, cy + radius, radius)
            ass:draw_stop()

            local icon_size = 30 + t * 4
            local path = scale_icon(ICON_PATHS[bezel.kind], cx - icon_size / 2, cy - icon_size / 2, icon_size)
            ass:new_event()
            ass:append(string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&HFFFFFF&\\1a&H%s&\\p1}%s{\\p0}", fg_a, path))
        end
    end

    if seek_state then
        local rem = seek_state.until_t - now
        if rem <= 0 then
            seek_state = nil
        else
            active = true
            local opacity = math.min(1, rem / 0.22)
            local sec = seek_state.amount
            local label = sec < 0 and string.format("« %ds", math.abs(sec)) or string.format("%ds »", sec)
            local cx = sec < 0 and (W * 0.24) or (W * 0.76)
            draw_pill(ass, cx, H * 0.5, label, opacity, 18, 10, 20)
        end
    end

    if pill_state then
        local opacity = 1
        if not pill_state.sticky then
            local rem = pill_state.until_t - now
            if rem <= 0 then
                pill_state = nil
            else
                opacity = math.min(1, rem / 0.22)
            end
        end
        if pill_state then
            active = true
            draw_pill(ass, W / 2, 46, pill_state.text, opacity, 16, 8, 17)
        end
    end

    if not active then
        if overlay.data ~= "" then
            overlay.data = ""
            overlay:remove()
        end
        timer:kill()
        return
    end

    overlay.res_x = W
    overlay.res_y = H
    if overlay.data ~= ass.text then
        overlay.data = ass.text
        overlay:update()
    end
end

timer = mp.add_periodic_timer(1 / 40, render)
timer:kill()

local function wake()
    timer:resume()
    render()
end

local function show_bezel(kind)
    bezel = {kind = kind, until_t = mp.get_time() + FADE_DURATION}
    wake()
end

local function show_pill(text, duration, sticky)
    pill_state = {text = text, until_t = mp.get_time() + (duration or VOLUME_DURATION), sticky = sticky or false}
    wake()
end

local function reset_state()
    ready_at = mp.get_time() + READY_DELAY
    last_pause = mp.get_property_bool("pause")
    last_mute = mp.get_property_bool("mute")
    last_volume = mp.get_property_number("volume")
    if hold_timer then
        hold_timer:kill()
        hold_timer = nil
    end
    if active_2x then
        mp.set_property_number("speed", prev_speed)
        active_2x = false
    end
    bezel = nil
    seek_state = nil
    pill_state = nil
    render()
end

mp.register_event("start-file", reset_state)
mp.register_event("file-loaded", function()
    ready_at = mp.get_time() + READY_DELAY
    last_pause = mp.get_property_bool("pause")
    last_mute = mp.get_property_bool("mute")
    last_volume = mp.get_property_number("volume")
end)
mp.register_event("end-file", reset_state)

mp.observe_property("pause", "bool", function(_, val)
    if val == nil then return end
    if mp.get_time() >= ready_at and last_pause ~= nil and val ~= last_pause then
        show_bezel(val and "pause" or "play")
    end
    last_pause = val
end)

mp.observe_property("mute", "bool", function(_, val)
    if val == nil then return end
    if mp.get_time() >= ready_at and last_mute ~= nil and val ~= last_mute then
        show_bezel(val and "mute" or "unmute")
    end
    last_mute = val
end)

mp.observe_property("volume", "number", function(_, val)
    if val == nil then return end
    if mp.get_time() >= ready_at and last_volume ~= nil and math.abs(val - last_volume) >= 0.5 then
        local vol_str = (val % 1 == 0) and string.format("%.0f%%", val) or string.format("%.1f%%", val)
        show_pill("Volume: " .. vol_str, VOLUME_DURATION, false)
    end
    last_volume = val
end)

mp.register_script_message("seek", function(sec_str)
    local sec = tonumber(sec_str)
    if not sec or sec == 0 then return end
    mp.commandv("seek", tostring(sec))
    local now = mp.get_time()
    if seek_state and seek_state.until_t > now and ((seek_state.amount < 0) == (sec < 0)) then
        seek_state.amount = seek_state.amount + sec
        seek_state.until_t = now + SEEK_DURATION
    else
        seek_state = {amount = sec, until_t = now + SEEK_DURATION}
    end
    wake()
end)

local function stop_2x()
    if hold_timer then
        hold_timer:kill()
        hold_timer = nil
    end
    if active_2x then
        mp.set_property_number("speed", prev_speed)
        active_2x = false
        if pill_state and pill_state.sticky then
            pill_state = nil
        end
        render()
        return true
    end
    return false
end

mp.add_key_binding("MBTN_LEFT", "hold-2x", function(table)
    local ev = table and table.event
    if ev == "down" then
        if hold_timer then hold_timer:kill() end
        prev_speed = mp.get_property_number("speed", 1.0)
        hold_timer = mp.add_timeout(HOLD_2X_DELAY, function()
            hold_timer = nil
            active_2x = true
            mp.set_property_number("speed", 2.0)
            show_pill("2x »", 60, true)
        end)
    elseif ev == "up" or ev == "cancel" then
        stop_2x()
    end
end, {complex = true})

mp.register_event("shutdown", function()
    timer:kill()
    if overlay.data ~= "" then
        overlay.data = ""
        overlay:remove()
    end
end)
