-- Reduz em 25% o brilho das barras desfocadas sem alterar o video.
local overlay = mp.create_osd_overlay("ass-events")
overlay.z = -100

local last_geometry = nil

local function rectangle(x0, y0, x1, y1)
    if x1 <= x0 or y1 <= y0 then return nil end
    return string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H000000&\\1a&HBF&\\p1}m %d %d l %d %d %d %d %d %d{\\p0}",
        x0, y0, x1, y0, x1, y1, x0, y1)
end

local function refresh()
    if mp.get_property("border-background") ~= "blur"
        or not mp.get_property_native("video-out-params") then
        if last_geometry then overlay:remove() end
        last_geometry = nil
        return
    end

    local d = mp.get_property_native("osd-dimensions")
    if not d or not d.w or not d.h or d.w <= 0 or d.h <= 0 then return end

    local w, h = math.floor(d.w), math.floor(d.h)
    local mt = math.max(0, math.min(h, math.floor(d.mt or 0)))
    local mb = math.max(0, math.min(h - mt, math.floor(d.mb or 0)))
    local ml = math.max(0, math.min(w, math.floor(d.ml or 0)))
    local mr = math.max(0, math.min(w - ml, math.floor(d.mr or 0)))
    local geometry = table.concat({w, h, mt, mb, ml, mr}, ":")
    if geometry == last_geometry then return end

    local visible = {}
    for _, part in ipairs({
        rectangle(0, 0, w, mt) or "",
        rectangle(0, h - mb, w, h) or "",
        rectangle(0, mt, ml, h - mb) or "",
        rectangle(w - mr, mt, w, h - mb) or "",
    }) do
        if part ~= "" then visible[#visible + 1] = part end
    end
    if #visible == 0 then
        overlay:remove()
    else
        overlay.res_x, overlay.res_y = w, h
        overlay.data = table.concat(visible, "\n")
        overlay:update()
    end
    last_geometry = geometry
end

mp.add_periodic_timer(0.25, refresh)
mp.register_event("file-loaded", refresh)
