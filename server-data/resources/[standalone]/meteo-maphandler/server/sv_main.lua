-- Decides which maps we load and deals with scripts that would fight us
-- Map files are read; the only write empties a list we take over (ownLoader.patch)

-- Their config file, read in a sandbox
---@param resource string
---@param file string
---@param path string dot path, e.g. 'Standalone.enabled'
---@return any
local function readFlag(resource, file, path)
    local code = LoadResourceFile(resource, file)
    if not code then return nil end

    -- own Config, or theirs lands in ours
    local env = setmetatable({ Config = {} }, { __index = _G })
    local chunk = load(code, ('@@%s/%s'):format(resource, file), 't', env)
    if not chunk or not pcall(chunk) then return nil end

    local node = env.Config
    for part in path:gmatch('[^%.]+') do
        if type(node) ~= 'table' then return nil end
        node = node[part]
    end
    return node
end

-- Index of the brace closing the table opened at `open`
---@param code string
---@param open integer
---@return integer?
local function closingBrace(code, open)
    local depth, i, n = 0, open, #code
    while i <= n do
        local c = code:sub(i, i)
        if c == '-' and code:sub(i, i + 1) == '--' then
            local level = code:match('^%[(=*)%[', i + 2)
            if level then
                local _, e = code:find(']' .. level .. ']', i + 4 + #level, true)
                if not e then return nil end
                i = e
            else
                i = code:find('\n', i, true) or n
            end
        elseif c == '"' or c == "'" then
            local j = i + 1
            while j <= n do
                local d = code:sub(j, j)
                if d == '\\' then j = j + 1 elseif d == c then break end
                j = j + 1
            end
            i = j
        elseif c == '[' and code:match('^%[=*%[', i) then
            local level = code:match('^%[(=*)%[', i)
            local _, e = code:find(']' .. level .. ']', i + 2 + #level, true)
            if not e then return nil end
            i = e
        elseif c == '{' then
            depth = depth + 1
        elseif c == '}' then
            depth = depth - 1
            if depth == 0 then return i end
        end
        i = i + 1
    end
end

-- Their `key = { ... }` becomes `key = {}`, original kept once as a backup
---@param resource string
---@param file string
---@param key string
---@return boolean
local function emptyTable(resource, file, key)
    local code = LoadResourceFile(resource, file)
    if not code then return false end

    local _, open = code:find('%f[%w_]' .. key .. '%s*=%s*{')
    if not open then return false end
    local close = closingBrace(code, open)
    if not close then return false end

    local patched = code:sub(1, open) .. '}' .. code:sub(close + 1)
    if not load(patched, '@' .. file, 't', {}) then return false end

    if not LoadResourceFile(resource, file .. '.meteo-backup') then
        SaveResourceFile(resource, file .. '.meteo-backup', code, -1)
    end
    return SaveResourceFile(resource, file, patched, -1) == true
end

---@param state string
local function running(state)
    return state == 'started' or state == 'starting'
end

---@param map table
local function handleConflicts(map)
    for _, resource in ipairs(map.conflicts or {}) do
        if running(GetResourceState(resource)) then
            if Config.stopConflicts then
                StopResource(resource)
                Warn(('Stopped %s, meteo-maphandler runs %s instead. Remove it from your server.cfg.'):format(resource, map.label))
            else
                Warn(('%s is running and fights meteo-maphandler over %s. Stop it or remove it from your server.cfg.'):format(resource, map.label))
            end
        end
    end
end

-- Ours only when the map's own loader is off
---@param map table
---@return boolean
local function takesOver(map)
    if not map.ownLoader then return true end

    local loader = map.ownLoader
    local flag = readFlag(map.resource, loader.file, loader.key)
    if loader.empty then
        if type(flag) == 'table' and next(flag) == nil then return true end
    elseif flag == false then
        return true
    end

    if flag == nil then
        Warn(('Could not read %s in %s/%s, so %s is left to it.'):format(loader.key, map.resource, loader.file, map.label))
    else
        Warn(('%s still loads itself. Set Config.%s = %s in %s/%s to hand it to meteo-maphandler.'):format(map.label, loader.key, loader.empty and '{}' or 'false', map.resource, loader.file))
    end
    return false
end

local function evaluate()
    local active = {}

    for id, map in pairs(Config.maps) do
        if running(GetResourceState(map.resource)) and takesOver(map) then
            active[id] = true
            handleConflicts(map)
        else
            active[id] = false
        end
        DebugPrint(map.label, active[id] and 'handled here' or 'not handled')
    end

    GlobalState[StateKey] = active
end

-- Resources this cares about
local watched = {}
for _, map in pairs(Config.maps) do
    watched[map.resource] = true
    for _, resource in ipairs(map.conflicts or {}) do watched[resource] = true end
end

-- Runs on load, before [assets] starts the maps
for _, map in pairs(Config.maps) do
    local loader = map.ownLoader
    if loader and loader.patch and loader.empty then
        local key = loader.key:match('[^%.]+$')
        local flag = readFlag(map.resource, loader.file, loader.key)
        if type(flag) == 'table' and next(flag) ~= nil then
            if emptyTable(map.resource, loader.file, key) then
                print(('^2[METEO MAPHANDLER] Emptied Config.%s in %s/%s, meteo-maphandler runs %s.^0'):format(loader.key, map.resource, loader.file, map.label))
                if running(GetResourceState(map.resource)) then
                    StopResource(map.resource)
                    StartResource(map.resource)
                end
            else
                Warn(('Could not empty Config.%s in %s/%s. Set it to {} by hand.'):format(loader.key, map.resource, loader.file))
            end
        end
    end
end

CreateThread(evaluate)

-- Late starts and restarts
AddEventHandler('onResourceStart', function(resource)
    if watched[resource] then SetTimeout(500, evaluate) end
end)

AddEventHandler('onResourceStop', function(resource)
    if resource == GetCurrentResourceName() then
        GlobalState[StateKey] = nil
        return
    end
    if watched[resource] then SetTimeout(500, evaluate) end
end)
