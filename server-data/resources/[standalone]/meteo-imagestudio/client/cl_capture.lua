local grabbed = {}
local measured = {}
local nextId = 0

local FULL = { x = 0.0, y = 0.0, w = 1.0, h = 1.0 }
local isolate = nil     -- function(on) that hides the item, set per subject
local hideSubject = nil -- function(on) that hides the whole subject
local frameHasNui = false   -- GTA V Enhanced bakes NUI and FiveM overlays into the frame

function WaitFor(getter, timeout)
    local deadline = GetGameTimer() + timeout
    while GetGameTimer() < deadline do
        local v = getter()
        if v ~= nil then return v end
        Wait(0)
    end
    return nil
end

function NextId()
    nextId = nextId + 1
    return nextId
end

RegisterNUICallback('grabbed', function(data, cb)
    if data.id then grabbed[data.id] = data end
    if data.nui == true then frameHasNui = true end
    cb({})
end)

RegisterNUICallback('frameInfo', function(data, cb)
    frameHasNui = data.nui == true
    cb({})
end)

function CaptureFrameHasNui()
    return frameHasNui
end

RegisterNUICallback('measured', function(data, cb)
    if data.id then measured[data.id] = data end
    cb({})
end)

local function grabOnce(region, scale, expect, settle, frames)
    local id = NextId()
    grabbed[id] = nil
    SendNUIMessage({
        action = 'grab', id = id, region = region, scale = scale,
        expect = expect, settle = settle, frames = frames,
    })
    local r = WaitFor(function() return grabbed[id] end, Config.capture.timeout)
    grabbed[id] = nil
    return (r and r.ok) and id or nil
end

-- Dark and light backdrop, one grab each, ids always dark first. `speed` nil
-- means a quick measure grab; `reverse` shoots light first, saving a flip.
local function grabPair(region, scale, speed, reverse)
    local ids = {}
    local order = reverse and { 2, 1 } or { 1, 2 }
    local cols = { Config.capture.dark, Config.capture.light }
    for _, n in ipairs(order) do
        local col = cols[n]
        StudioShotColor(col)
        Wait(0)
        local id = speed
            and grabOnce(region, scale, col, speed.settleFrames, speed.averageFrames)
            or grabOnce(region, scale, col, 1, 1)
        if not id then
            StudioShotColor(nil)
            return nil
        end
        ids[n] = id
    end
    return ids
end

-- Kinds that draw more than the item (clothing on a ped) hand over a toggle;
-- every shot then also grabs a pair without the item, and the page keeps only
-- what changed. `hide` hides the whole subject, used the same way when
-- overlays are baked into the frame.
function CaptureIsolate(fn, hide)
    isolate = fn
    hideSubject = hide
end

-- On Enhanced the backdrop stays on the shot colour; the run puts it back
local function endShotColor()
    if not frameHasNui then StudioShotColor(nil) end
end

local function grabWithBase(region, scale, speed)
    local ids = grabPair(region, scale, speed)
    local toggle = isolate or (frameHasNui and hideSubject)
    if not ids or not toggle then
        endShotColor()
        return ids, nil
    end
    toggle(true)
    -- no colour switch proves the hidden frame is fresh; give it time instead
    local frames = isolate and 3 or 5
    for _ = 1, frames do Wait(0) end
    local base = grabPair(region, scale, speed, not isolate)
    endShotColor()
    toggle(false)
    Wait(0)
    Wait(0)
    Wait(0)
    if not base then return nil end
    return ids, base
end

-- The real silhouette box on screen, from a half-size full-frame matte.
-- false means the frames were read but nothing was there (an empty item).
local function measureOutline()
    local ids, base = grabWithBase(FULL, 0.5, nil)
    if not ids then return nil end
    local id = NextId()
    measured[id] = nil
    SendNUIMessage({ action = 'measure', id = id, grabs = ids, base = base, region = FULL })
    local r = WaitFor(function() return measured[id] end, Config.capture.timeout)
    measured[id] = nil
    if not r or not r.ok then return nil end
    return r.box or false
end

-- Frames the subject from its real outline. A box touching the screen edge is
-- cut off, so the camera backs away first. `passes` 2 re-measures to land
-- exactly (small items need it). Returns 'ok', 'empty' or 'fail'.
function FitOutline(passes)
    Wait(0)
    if not CameraIsRendering() then return 'fail' end

    local ok, pass, backoffs = false, 0, 0
    local edge = 0.004
    while pass < passes do
        local box = measureOutline()
        if box == false and not ok then return 'empty' end
        if not box then break end
        if backoffs < 12 and (box.x < edge or box.y < edge or box.x + box.w > 1 - edge or box.y + box.h > 1 - edge) then
            backoffs = backoffs + 1
            -- addon models with broken bounds
            CameraBackOff(backoffs <= 2 and 1.4 or 2.0)
        else
            pass = pass + 1
            ok = true
            local size = math.max(box.w, box.h)
            local cx = math.abs(box.x + box.w * 0.5 - 0.5)
            local cy = math.abs(box.y + box.h * 0.5 - 0.5)
            if math.abs(size - CameraFill()) < 0.01 and cx < 0.005 and cy < 0.005 then
                CameraSetBox(box)
                break
            end
            CameraNudge(box)
        end
        Wait(0)
        Wait(0)
    end
    if backoffs > 2 then DebugPrint(('outline ran off screen, backed off %d times'):format(backoffs)) end
    return ok and 'ok' or 'fail'
end

-- The final shot: dark and light grabs of the subject region at full size.
-- Returns the grab ids, the region and the without-item ids (or nil).
function Shoot(speed)
    local region = CameraRegion()
    local ids, base = grabWithBase(region, 1.0, speed)
    if not ids then return nil end
    return ids, region, base
end
