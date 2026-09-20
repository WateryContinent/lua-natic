local channel_name, encoded = ...
local channel = love.thread.getChannel(channel_name)
local function post(value)
    channel:push(require('portable_loader.mod_json').encode(value))
end

local search_job = false
local ok, result = pcall(function()
    local job = require('portable_loader.mod_json').decode(encoded)
    if job.kind == 'search' then
        search_job = true
        return require('portable_loader.mod_network').search(job.query or '', job.page or 1)
    end
    local library = require('portable_loader.mod_storage').install(true)
    local archive = require('portable_loader.mod_archive')
    local network = require('portable_loader.mod_network')
    local prepared, ids = {}, job.existing
    for i, action in ipairs(job.installs) do
        post({kind = 'progress', message = 'Preparing ' .. i .. '/' .. #job.installs .. ': ' .. action.name})
        local contents
        if action.import then
            contents = library.read_import(action.import)
        else
            contents = network.download(action.repo, action.ref)
        end
        local normalized, meta = archive.prepare(contents, action.name)
        assert(not action.expected_id or action.expected_id:match('^github:') or meta.id == action.expected_id, 'Downloaded mod ID does not match the catalog: ' .. meta.id)
        assert(not ids[meta.id:lower()], 'Already installed: ' .. meta.name .. '. Remove the downloaded copy in a separate apply, or use the installer to replace a bundled copy.')
        ids[meta.id:lower()] = true
        local file = library.store_archive(normalized)
        prepared[#prepared + 1] = {kind = 'm', id = meta.id, name = meta.name, version = meta.version,
            archive = file, dir = 'external_' .. meta.id, enabled = true}
    end
    return prepared
end)
if ok and search_job then post({kind = 'search_results', result = result})
elseif ok then post({kind = 'ready', entries = result})
else post({kind = 'error', message = tostring(result)}) end
