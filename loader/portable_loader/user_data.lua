-- Small, atomic files in the shared mod library, outside packaged game builds.
local M = {}
local function filename(name)
    assert(type(name) == 'string' and name:match('^[%w_.%-]+$') and not name:find('..', 1, true), 'Invalid user-data filename')
    return require('portable_loader.mod_storage').install(false).root .. '/' .. name
end
function M.read(name, limit)
    local file = io.open(filename(name), 'rb')
    if not file then return nil end
    local data = file:read((limit or 1024 * 1024) + 1)
    file:close()
    assert(data and #data <= (limit or 1024 * 1024), 'User-data file is too large')
    return data
end
function M.write(name, data)
    local final = filename(name)
    local temporary, previous = final .. '.next', final .. '.previous'
    local file, err = io.open(temporary, 'wb')
    assert(file, err)
    local ok, failure = file:write(data)
    local closed, close_error = file:close()
    assert(ok and closed, failure or close_error or 'Could not write user data')
    local old = io.open(final, 'rb')
    if old then
        old:close()
        os.remove(previous)
        assert(os.rename(final, previous))
    end
    local moved, move_error = os.rename(temporary, final)
    if not moved then
        if old then assert(os.rename(previous, final), 'Could not restore previous user data') end
        error(move_error)
    end
    os.remove(previous)
end
function M.remove(name) return os.remove(filename(name)) end
function M.list()
    return love.filesystem.getDirectoryItems(require('portable_loader.mod_storage').install(false).mountpoint)
end
function M.read_json(name)
    local raw = M.read(name)
    return raw and require('portable_loader.mod_json').decode(raw) or nil
end
function M.write_json(name, value)
    M.write(name, require('portable_loader.mod_json').encode(value))
end
return M
