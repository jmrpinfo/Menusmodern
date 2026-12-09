local mp = require("mp")
local assdraw = require("mp.assdraw")

local preference = "user-data/ambient-lighting/enabled"
local saved_path = mp.command_native({"expand-path", "~~state/ambient-lighting.state"})
local overlay = mp.create_osd_overlay("ass-events")
overlay.z = -1000

local saved = saved_path and io.open(saved_path, "r")
local enabled = not saved or saved:read("*l") ~= "no"
if saved then saved:close() end
mp.set_property_bool(preference, enabled)

local stops = 5
local animation_interval, transition_duration = 1 / 40, 0.14
local min_capture_interval = 0.10
local dimensions, bars, palette, target_palette
local transition_end, last_animation, readback_cost
local ready, pending = false, false
local generation, last_position, next_capture = 0, nil, 0

local function clear()
    if overlay.data ~= "" then
        overlay.data = ""
        overlay:remove()
    end
end

local function update_bars(d)
    dimensions = d
    bars = {}
    if not d or d.w <= 0 or d.h <= 0 then return end
    local x0 = math.max(0, d.ml or 0)
    local x1 = math.min(d.w, d.w - (d.mr or 0))
    local y0 = math.max(0, d.mt or 0)
    local y1 = math.min(d.h, d.h - (d.mb or 0))
    if x0 >= x1 or y0 >= y1 then return end

    -- Axis coordinates are measured along the edge; inner is next to the picture.
    if x0 > 2 then bars[#bars + 1] = {side = "left", vertical = true, start = 0, finish = d.h, inner = x0, outer = 0} end
    if d.w - x1 > 2 then bars[#bars + 1] = {side = "right", vertical = true, start = 0, finish = d.h, inner = x1, outer = d.w} end
    if y0 > 2 then bars[#bars + 1] = {side = "top", start = x0, finish = x1, inner = y0, outer = 0} end
    if d.h - y1 > 2 then bars[#bars + 1] = {side = "bottom", start = x0, finish = x1, inner = y1, outer = d.h} end
end

local function sample_palette(frame, viewport)
    local result = {}
    if type(frame.data) ~= "string" or not frame.w or not frame.h or not frame.stride
        or frame.w <= 0 or frame.h <= 0 or frame.stride < frame.w * 4 then return nil end

    local x0, y0, x1, y1 = 0, 0, frame.w - 1, frame.h - 1
    if viewport then
        -- Scaled captures contain the margins. Sample only the visible picture.
        local sx, sy = frame.w / viewport.w, frame.h / viewport.h
        x0 = math.ceil(math.max(0, viewport.ml or 0) * sx)
        y0 = math.ceil(math.max(0, viewport.mt or 0) * sy)
        x1 = frame.w - math.ceil(math.max(0, viewport.mr or 0) * sx) - 1
        y1 = frame.h - math.ceil(math.max(0, viewport.mb or 0) * sy) - 1
        if x1 < x0 or y1 < y0 then return nil end
    end

    local function sample(u, v)
        local x = x0 + math.floor(math.max(0, math.min(1, u)) * (x1 - x0) + 0.5)
        local y = y0 + math.floor(math.max(0, math.min(1, v)) * (y1 - y0) + 0.5)
        local offset = y * frame.stride + x * 4 + 1
        return frame.data:byte(offset, offset + 2)
    end

    -- Use only averaged colors. The displayed fields contain no image pixels or detail.
    for _, side in ipairs({"left", "right", "top", "bottom"}) do
        local edge = {}
        result[side] = edge
        for i = 1, stops do
            local red, green, blue, sum = 0, 0, 0, 0
            local center = (i - 0.5) / stops
            for along = -3, 3 do
                local p = center + along * 0.065
                for depth = 1, 7 do
                    local q = 0.025 + (depth - 1) * 0.046
                    local r, g, b
                    if side == "left" then r, g, b = sample(q, p)
                    elseif side == "right" then r, g, b = sample(1 - q, p)
                    elseif side == "top" then r, g, b = sample(p, q)
                    else r, g, b = sample(p, 1 - q) end
                    if not b then return nil end
                    local weight = (5 - math.abs(along)) * (8 - depth)
                    red, green, blue = red + r * weight, green + g * weight, blue + b * weight
                    sum = sum + weight
                end
            end
            local channels = {red / sum, green / sum, blue / sum}
            local light = 0.2126 * channels[1] + 0.7152 * channels[2] + 0.0722 * channels[3]
            for j = 1, 3 do
                channels[j] = channels[j] * 0.82 + light * 0.18
            end
            edge[i] = channels
        end
    end
    return result
end

local function draw()
    if not enabled or not ready or not dimensions or not palette or not bars or #bars == 0 then
        clear()
        return
    end
    local ass = assdraw.ass_new()
    for _, bar in ipairs(bars) do
        local span = (bar.finish - bar.start) / stops
        local depth = math.abs(bar.outer - bar.inner)
        local direction = bar.outer > bar.inner and 1 or -1
        local blur = math.max(3, math.min(span * 0.42, depth * 0.52, 60))
        local outer_fade = bar.outer + direction * depth * 0.08
        local behind_edge = bar.inner - direction * blur * 2
        local low, high = math.min(outer_fade, behind_edge), math.max(outer_fade, behind_edge)
        local b0, b1 = math.min(bar.inner, bar.outer), math.max(bar.inner, bar.outer)
        for i, rgb in ipairs(palette[bar.side]) do
            local a0 = bar.start + (i - 1) * span
            local a1 = bar.start + i * span
            if i == 1 then a0 = a0 - blur * 2 end
            if i == stops then a1 = a1 + blur * 2 end

            local x0, y0, x1, y1 = bar.start, b0, bar.finish, b1
            local rx0, ry0, rx1, ry1 = a0, low, a1, high
            if bar.vertical then
                x0, y0, x1, y1 = b0, bar.start, b1, bar.finish
                rx0, ry0, rx1, ry1 = low, a0, high, a1
            end
            ass:new_event()
            ass:append(string.format(
                "{\\an7\\pos(0,0)\\bord0\\shad0\\blur%.2f\\1c&H%02X%02X%02X&\\1a&HBC&\\clip(%d,%d,%d,%d)}",
                blur, math.floor(rgb[3] + 0.5), math.floor(rgb[2] + 0.5), math.floor(rgb[1] + 0.5),
                x0, y0, x1, y1))
            ass:draw_start()
            ass:rect_cw(rx0, ry0, rx1, ry1)
            ass:draw_stop()
        end
    end
    overlay.res_x, overlay.res_y = dimensions.w, dimensions.h
    if overlay.data ~= ass.text then
        overlay.data = ass.text
        overlay:update()
    end
end

local function set_palette(colors, now)
    if not palette then
        palette = colors
        draw()
        return
    end

    -- Ignore tiny variations so a steady scene does not keep redrawing the OSD.
    local reference = target_palette or palette
    for side, edge in pairs(colors) do
        for i, rgb in ipairs(edge) do
            for j = 1, 3 do
                if math.abs(rgb[j] - reference[side][i][j]) >= 2 then
                    target_palette = colors
                    transition_end, last_animation = now + transition_duration, now
                    return
                end
            end
        end
    end
end

local function animate(now)
    if not target_palette then return end
    if now >= transition_end then
        palette, target_palette = target_palette, nil
    else
        local step = (now - last_animation) / (transition_end - last_animation)
        for side, edge in pairs(palette) do
            for i, rgb in ipairs(edge) do
                local target = target_palette[side][i]
                for j = 1, 3 do
                    rgb[j] = rgb[j] + (target[j] - rgb[j]) * step
                end
            end
        end
        last_animation = now
    end
    draw()
end

local function sample(now)
    if now < next_capture or pending then return end
    next_capture = now + min_capture_interval
    if mp.get_property_bool("seeking") or mp.get_property_bool("window-minimized") then return end
    local position = mp.get_property_number("time-pos")
    if not position or position == last_position then return end
    local width = mp.get_property_number("video-out-params/w", 1920)
    local height = mp.get_property_number("video-out-params/h", 1080)
    local pixels = width * height
    local window_pixels = dimensions.w * dimensions.h
    local viewport
    if window_pixels < pixels * 0.75 then
        viewport = dimensions
        pixels = window_pixels
    end

    -- Keep expensive GPU readbacks independent of the animation cadence.
    local interval = math.max(min_capture_interval, pixels / 12000000)
    next_capture = now + interval
    pending = true
    local requested_generation = generation
    mp.command_native_async({"screenshot-raw", viewport and "scaled" or "video", "rgba"}, function(success, frame)
        pending = false
        if not enabled or requested_generation ~= generation or not bars or #bars == 0 then return end
        local elapsed = mp.get_time() - now
        readback_cost = readback_cost and (0.75 * readback_cost + 0.25 * elapsed) or elapsed
        next_capture = now + math.max(interval, readback_cost * 6)
        if not success or type(frame) ~= "table" then return end
        if viewport and viewport ~= dimensions then return end
        local next_palette = sample_palette(frame, viewport)
        if not next_palette then return end
        last_position = position
        set_palette(next_palette, mp.get_time())
    end)
end

local function tick()
    local now = mp.get_time()
    animate(now)
    sample(now)
end

local timer = mp.add_periodic_timer(animation_interval, tick)
timer:kill()
local function sync_timer()
    if enabled and ready and bars and #bars > 0 then
        timer:resume()
        tick()
    else
        timer:kill()
        clear()
    end
end

mp.observe_property("osd-dimensions", "native", function(_, value)
    update_bars(value)
    draw()
    sync_timer()
end)

mp.register_event("playback-restart", function()
    local video = mp.get_property_native("current-tracks/video")
    ready = video ~= nil and not video.image and not video.albumart
    generation = generation + 1
    palette, target_palette, last_position = nil, nil, nil
    next_capture = 0
    sync_timer()
end)

local function reset()
    generation = generation + 1
    ready, palette, target_palette, last_position = false, nil, nil, nil
    readback_cost, next_capture = nil, 0
    sync_timer()
end
mp.register_event("start-file", reset)
mp.register_event("end-file", reset)

mp.observe_property(preference, "bool", function(_, value)
    if value == nil or value == enabled then return end
    enabled = value
    generation = generation + 1
    palette, target_palette, last_position = nil, nil, nil
    next_capture = 0
    local file = saved_path and io.open(saved_path, "w")
    if file then
        file:write(enabled and "yes\n" or "no\n")
        file:close()
    end
    sync_timer()
end)

mp.register_event("shutdown", function()
    timer:kill()
    clear()
end)
