-- Keep Cryptid and standard saves isolated before the game loads any settings.
-- Only mod enable/disable choices are shared; run/profile data is never copied.
local M = {}
local state_file = 'portable_loader/mod-profile-state.cfg'

function M.select(fs)
    local base = fs.getIdentity()
    local identities = {standard = base .. '-standard', cryptid = base .. '-cryptid'}
    local roots, cryptid, initial = {}, {}, {}
    local raw_info = fs.getInfo
    for _, directory in ipairs(fs.getDirectoryItems('mods')) do
        local root = 'mods/' .. directory
        if directory:sub(1, 1) ~= '.' and raw_info(root, 'directory') then
            roots[#roots + 1] = root
            initial[root] = not not (raw_info('portable_config/' .. root .. '/.lovelyignore')
                or raw_info(root .. '/.lovelyignore'))
            local id = directory
            for _, filename in ipairs(fs.getDirectoryItems(root)) do
                if filename:sub(1, 2) ~= '._' and filename:match('%.json$') then
                    local text = fs.read(root .. '/' .. filename)
                    local found = text and text:match('"id"%s*:%s*"([^"\\]+)"')
                    if found then id = found; break end
                end
            end
            if id:lower() == 'cryptid' or directory:lower():match('^cryptid%-') then
                cryptid[root] = true
            end
        end
    end

    local function switch(identity)
        -- LOVE 11.5 returns no Lua values on success, rather than true.
        local ok, err = pcall(fs.setIdentity, identity, true)
        if not ok then error('Lua-natic could not select save profile ' .. identity .. ': ' .. tostring(err), 0) end
        if fs.getIdentity() ~= identity then
            error('Lua-natic could not activate save profile ' .. identity, 0)
        end
    end
    local function read_state()
        local text = fs.read(state_file)
        if not text then return nil end
        local revision = tonumber(text:match('^revision=(%d+)\n'))
        if not revision then return nil end
        local disabled = {}
        for root, value in text:gmatch('\n(mods/[^/\t\r\n]+)\t([01])') do
            disabled[root] = value == '1'
        end
        return {revision = revision, disabled = disabled}
    end
    -- At boot there are no game workers yet. Probe both profiles, then settle
    -- on one identity for the entire process (including all later worker IO).
    local latest
    for _, mode in ipairs({'standard', 'cryptid'}) do
        switch(identities[mode])
        local state = read_state()
        if state and (not latest or state.revision > latest.revision) then latest = state end
    end
    latest = latest or {revision = 0, disabled = initial}
    for _, root in ipairs(roots) do
        if latest.disabled[root] == nil then latest.disabled[root] = initial[root] end
    end
    local mode = 'standard'
    for root in pairs(cryptid) do
        if not latest.disabled[root] then mode = 'cryptid'; break end
    end
    switch(identities[mode])

    local function persist()
        local entries = {}
        for root in pairs(latest.disabled) do entries[#entries + 1] = root end
        table.sort(entries)
        local out = {'revision=' .. latest.revision}
        for _, root in ipairs(entries) do
            out[#out + 1] = root .. '\t' .. (latest.disabled[root] and '1' or '0')
        end
        local ok, err = fs.createDirectory('portable_loader')
        if not ok then return false, err end
        return fs.write(state_file, table.concat(out, '\n') .. '\n')
    end
    local ok, err = persist()
    if not ok then
        error('Lua-natic cannot write save profile ' .. identities[mode] .. ': ' .. tostring(err), 0)
    end

    local state = {identity = identities[mode], mode = mode}
    local function marker_root(path)
        if type(path) ~= 'string' then return nil end
        return path:gsub('^portable_config/', ''):match('^(mods/[^/]+)/%.lovelyignore$')
    end
    function state.set_marker(path, disabled)
        local root = marker_root(path)
        if not root then return nil end
        local previous, revision = latest.disabled[root], latest.revision
        latest.disabled[root], latest.revision = disabled, revision + 1
        local saved, failure = persist()
        if not saved then
            latest.disabled[root], latest.revision = previous, revision
            return false, failure
        end
        return true
    end
    function fs.getInfo(path, filter, info)
        local root = marker_root(path)
        if root and latest.disabled[root] ~= nil then
            if not latest.disabled[root] then return nil end
            if type(filter) == 'table' then info, filter = filter, nil end
            if filter and filter ~= 'file' then return nil end
            local result = info or {}
            result.type, result.size, result.modtime = 'file', 0, 0
            return result
        end
        return raw_info(path, filter, info)
    end
    return state
end

return M
