local M = {}
local marker = 'Lua-natic version: '
local version = 'unknown'

function M.decorate(message)
    message = tostring(message)
    if message:find(marker, 1, true) then return message end
    return message .. '\n\n' .. marker .. version
        .. '\nHaving issues? Open an issue and include this crash report:'
        .. '\nhttps://github.com/WateryContinent/lua-natic/issues'
end

function M.install()
    local ok, value = pcall(love.filesystem.read, 'portable_loader/version.txt')
    if ok and type(value) == 'string' then
        version = value:match('^%s*(.-)%s*$')
        if version == '' then version = 'unknown' end
    end
    local handler = love.errorhandler or love.errhand
    if type(handler) ~= 'function' then return end
    local function on_error(message, ...)
        return handler(M.decorate(message), ...)
    end
    love.errorhandler = on_error
    love.errhand = on_error
end

return M
