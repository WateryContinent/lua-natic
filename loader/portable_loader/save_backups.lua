local M = {}
local store = require('portable_loader.user_data')
local json = require('portable_loader.mod_json')
local MAX_BYTES, MAX_FILES = 64 * 1024 * 1024, 2048
local ignored = {mods = true, resources = true, engine = true, functions = true,
    localization = true, portable_loader = true, portable_config = true, _lua_natic_library = true}

local function safe_path(path)
    assert(type(path) == 'string' and #path > 0 and #path < 1024 and not path:find('[%c\\:]')
        and path:sub(1, 1) ~= '/', 'Invalid save path')
    for part in path:gmatch('[^/]+') do assert(part ~= '.' and part ~= '..', 'Invalid save path') end
    assert(not ignored[path:match('^[^/]+')], 'Not a game-save path')
    return path
end
local function token(id)
    assert(type(id) == 'string' and id:match('^backup%-%d+%-%d+$'), 'Invalid backup ID')
    return id
end
local function read_file(path, limit)
    local file, err = io.open(path, 'rb')
    assert(file, err)
    local data = file:read(limit + 1)
    file:close()
    assert(data and #data <= limit, 'Save file exceeds backup limit')
    return data
end
local function write_file(path, data)
    local file, err = io.open(path, 'wb')
    assert(file, err)
    local ok, failure = file:write(data)
    local closed, close_error = file:close()
    assert(ok and closed, failure or close_error or 'Could not write save file')
end
local function exists(path)
    local file = io.open(path, 'rb')
    if file then file:close(); return true end
    return false
end
local function fingerprint(data)
    return love.data.encode('string', 'hex', love.data.hash('sha256', data))
end
function M.list()
    local result = {}
    for _, name in ipairs(store.list()) do
        if name:match('^backup%-%d+%-%d+%.json$') then
            local ok, meta = pcall(store.read_json, name)
            if ok and type(meta) == 'table' and meta.format == 1
                and meta.identity == love.filesystem.getIdentity() and type(meta.id) == 'string'
                and name == meta.id .. '.json' and meta.id:match('^backup%-%d+%-%d+$') then
                result[#result + 1] = meta
            end
        end
    end
    table.sort(result, function(a, b) return (a.created or 0) > (b.created or 0) end)
    return result
end
function M.create(reason, preserve)
    local fs, files, total = love.filesystem, {}, 0
    local root = fs.getSaveDirectory():gsub('\\', '/'):gsub('/+$', '')
    local function walk(directory, depth)
        assert(depth <= 12, 'Save directories are nested too deeply')
        for _, name in ipairs(fs.getDirectoryItems(directory)) do
            local relative = directory == '' and name or directory .. '/' .. name
            local real = fs.getRealDirectory(relative)
            real = real and real:gsub('\\', '/'):gsub('/+$', '')
            if real == root and name:sub(1, 1) ~= '.' and not ignored[relative:match('^[^/]+')]
                and not relative:find('.ln-restore-', 1, true) then
                local info = fs.getInfo(relative)
                if info and info.type == 'directory' then walk(relative, depth + 1)
                elseif info and info.type == 'file' then
                    safe_path(relative)
                    assert(#files < MAX_FILES, 'Too many save files to back up')
                    local data = read_file(root .. '/' .. relative, math.min(16 * 1024 * 1024, MAX_BYTES - total))
                    total = total + #data
                    files[#files + 1] = {path = relative, size = #data, hash = fingerprint(data),
                        data = love.data.encode('string', 'base64', data)}
                end
            end
        end
    end
    walk('', 0)
    local id = 'backup-' .. os.time() .. '-' .. math.random(100000, 999999)
    local snapshot = {format = 1, identity = fs.getIdentity(), files = files}
    local meta = {format = 1, id = id, identity = snapshot.identity, created = os.time(),
        reason = tostring(reason or 'Manual backup'), files = #files, bytes = total}
    store.write(id .. '.dat', love.data.compress('string', 'zlib', json.encode(snapshot)))
    store.write_json(id .. '.json', meta)
    for index, old in ipairs(M.list()) do
        if index > 10 and old.id ~= preserve and old.id ~= id then
            store.remove(old.id .. '.json')
            store.remove(old.id .. '.dat')
        end
    end
    return meta
end
local function load_snapshot(id)
    token(id)
    local packed = assert(store.read(id .. '.dat', MAX_BYTES * 2), 'Backup data is missing')
    local raw = love.data.decompress('string', 'zlib', packed)
    assert(#raw <= MAX_BYTES * 2, 'Backup is too large')
    local snapshot = json.decode(raw)
    assert(snapshot.format == 1 and snapshot.identity == love.filesystem.getIdentity(), 'Backup belongs to a different save identity')
    assert(type(snapshot.files) == 'table' and #snapshot.files <= MAX_FILES, 'Invalid backup file list')
    local seen, total = {}, 0
    for _, file in ipairs(snapshot.files) do
        safe_path(file.path)
        assert(not seen[file.path:lower()], 'Duplicate save path')
        seen[file.path:lower()] = true
        file.contents = love.data.decode('string', 'base64', file.data)
        total = total + #file.contents
        assert(total <= MAX_BYTES and #file.contents == file.size and fingerprint(file.contents) == file.hash, 'Backup integrity check failed')
    end
    return snapshot
end
function M.request_restore(id)
    assert(G.STAGE == G.STAGES.MAIN_MENU, 'Return to the main menu before restoring saves')
    load_snapshot(id)
    M.create('Before restoring a backup', id)
    store.write_json('pending-save-restore.json', {id = id, identity = love.filesystem.getIdentity()})
    love.event.quit('restart')
end
function M.restore_pending()
    local request = store.read_json('pending-save-restore.json')
    if not request then return end
    assert(request.identity == love.filesystem.getIdentity(), 'Pending backup restore belongs to a different save identity; your saves were not replaced')
    local snapshot = load_snapshot(request.id)
    local fs, root = love.filesystem, love.filesystem.getSaveDirectory()
    local previous_files = {}
    for _, file in ipairs(snapshot.files) do
        local parent = file.path:match('^(.*)/')
        if parent then assert(fs.createDirectory(parent)) end
        local destination = root .. '/' .. file.path
        local previous = destination .. '.ln-restore-old'
        local temporary = destination .. '.ln-restore-next'
        -- Resume safely if the process stopped between the two renames.
        if exists(previous) and not exists(destination) then assert(os.rename(previous, destination)) end
        write_file(temporary, file.contents)
        if exists(destination) then
            os.remove(previous)
            assert(os.rename(destination, previous))
        end
        local ok, err = os.rename(temporary, destination)
        if not ok then
            if exists(previous) then os.rename(previous, destination) end
            error('Restore interrupted; it will retry on restart: ' .. tostring(err))
        end
        previous_files[#previous_files + 1] = previous
    end
    assert(store.remove('pending-save-restore.json'))
    for _, filename in ipairs(previous_files) do os.remove(filename) end
end

function M.install()
    if M.installed then return end
    M.installed = true
    local page, status = 1, ''
    local function text(value, scale)
        return {n = G.UIT.R, config = {align = 'cm', padding = 0.06}, nodes = {
            {n = G.UIT.T, config = {text = value, scale = scale or 0.3, colour = G.C.WHITE}}}}
    end
    local function home_only()
        if G.STAGE == G.STAGES.MAIN_MENU then return true end
        status = 'Return to the main menu to create or restore a backup.'
        return false
    end
    G.FUNCS.lua_natic_backups = function()
        local backups = M.list()
        local pages = math.max(1, math.ceil(#backups / 4))
        page = math.min(page, pages)
        local nodes = {text('Save backups', 0.6), text('Save identity: ' .. love.filesystem.getIdentity(), 0.28),
            text('Keeps the latest 10 backups for this save identity.', 0.25),
            UIBox_button({label = {'Create backup'}, button = 'ln_backup_create', minw = 4.5, colour = G.C.BLUE})}
        for i = (page - 1) * 4 + 1, math.min(page * 4, #backups) do
            local backup = backups[i]
            nodes[#nodes + 1] = text(os.date('%d %b %Y %H:%M', backup.created) .. ' - ' .. tostring(backup.reason):sub(1, 42), 0.26)
            nodes[#nodes + 1] = UIBox_button({label = {'Restore...'}, button = 'ln_backup_confirm',
                ref_table = backup, minw = 3.5, minh = 0.4, scale = 0.3, colour = G.C.ORANGE})
        end
        if #backups == 0 then nodes[#nodes + 1] = text('No backups yet.', 0.3) end
        nodes[#nodes + 1] = {n = G.UIT.R, config = {align = 'cm', padding = 0.05}, nodes = {
            UIBox_button({label = {'<'}, button = 'ln_backup_page', ref_table = {delta = -1}, minw = 0.8, col = true}),
            {n = G.UIT.C, config = {align = 'cm'}, nodes = {text(page .. '/' .. pages)}},
            UIBox_button({label = {'>'}, button = 'ln_backup_page', ref_table = {delta = 1, pages = pages}, minw = 0.8, col = true})}}
        nodes[#nodes + 1] = text(status:sub(1, 95), 0.25)
        G.FUNCS.overlay_menu({definition = create_UIBox_generic_options({contents = nodes, back_func = 'lua_natic_preferences'})})
    end
    G.FUNCS.ln_backup_create = function()
        if home_only() then
            local ok, err = pcall(M.create, 'Manual backup')
            status = ok and 'Backup saved.' or tostring(err)
        end
        G.FUNCS.lua_natic_backups()
    end
    G.FUNCS.ln_backup_page = function(e)
        page = math.max(1, math.min(e.config.ref_table.pages or page, page + e.config.ref_table.delta))
        G.FUNCS.lua_natic_backups()
    end
    G.FUNCS.ln_backup_confirm = function(e)
        if not home_only() then return G.FUNCS.lua_natic_backups() end
        G.FUNCS.overlay_menu({definition = create_UIBox_generic_options({back_func = 'lua_natic_backups', contents = {
            text('Restore this backup?', 0.5), text(os.date('%d %b %Y %H:%M', e.config.ref_table.created)),
            text('Captured save files will be replaced on restart.', 0.28),
            text('A safety backup of your current saves is made first.', 0.28),
            UIBox_button({label = {'Restore and restart'}, button = 'ln_backup_restore', ref_table = e.config.ref_table,
                minw = 5, colour = G.C.RED})}})})
    end
    G.FUNCS.ln_backup_restore = function(e)
        local ok, err = pcall(M.request_restore, e.config.ref_table.id)
        if not ok then status = tostring(err); G.FUNCS.lua_natic_backups() end
    end
end
return M
