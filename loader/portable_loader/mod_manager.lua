local M = {}
local installed = false

function M.install(runtime, preferences)
    preferences = preferences or {}
    local ui = require('portable_loader.mod_manager_ui')
    if installed then return end
    installed = true
    local fs, json = love.filesystem, require('portable_loader.mod_json')
    local library = require('portable_loader.mod_storage').install(false)
    local catalog, catalog_by_id, mods, pending = {}, {}, {}, {}
    local view, page, status, busy = 'Installed', 1, '', nil
    local aliases = {['LN-Wildcard'] = 'luanatic', HandyBalatro = 'Handy', Banner = 'banner'}

    local function shorten(value, n)
        value = tostring(value or ''):gsub('[%c]', ' ')
        return #value > n and value:sub(1, n - 3) .. '...' or value
    end

    local function protected(mod)
        local id = mod.id:lower()
        return id == 'steamodded' or id == 'smods'
    end

    local function visit(value, key)
        if type(value) ~= 'table' then return end
        if value.repo then
            local id = value.id or (type(key) == 'string' and key)
            if id then
                local entry = {}
                for k, v in pairs(value) do entry[k] = v end
                entry.id = aliases[id] or id
                entry.name = entry.label or entry.name or id
                entry.requires = entry.requires or {}
                entry.available = not entry.private and type(entry.ref) == 'string'
                    and entry.id ~= 'Steamodded' and entry.id ~= 'Amulet'
                catalog[#catalog + 1] = entry
                catalog_by_id[entry.id] = entry
                catalog_by_id[id] = entry
            end
        else
            for child_key, child in pairs(value) do visit(child, child_key) end
        end
    end
    local catalog_ok, data = pcall(function() return json.decode(assert(fs.read('portable_loader/mod-catalog.json'))) end)
    if catalog_ok then visit(data) else status = 'Catalog unavailable. Installed mods and ZIP imports are still available.' end
    table.sort(catalog, function(a, b) return a.name:lower() < b.name:lower() end)

    local function metadata(dir)
        local root = 'mods/' .. dir
        local fallback = {id = dir, name = dir, version = ''}
        for _, name in ipairs(fs.getDirectoryItems(root) or {}) do
            if name:match('%.json$') then
                local info = fs.getInfo(root .. '/' .. name)
                if info and (info.size or 0) < 256 * 1024 then
                    local ok, entry = pcall(json.decode, fs.read(root .. '/' .. name) or '')
                    if ok and type(entry) == 'table' and type(entry.id) == 'string' and (entry.main_file or entry.name or entry.prefix) then
                        return {id = entry.id, name = entry.name or entry.id, version = entry.version or ''}
                    end
                end
            elseif name:match('%.lua$') then
                local info = fs.getInfo(root .. '/' .. name)
                if info and (info.size or 0) < 256 * 1024 then
                    local header = (fs.read(root .. '/' .. name) or ''):sub(1, 8192)
                    local id = header:match('%-%-%- MOD_ID:%s*([^\r\n]+)')
                    if id then fallback = {id = id, name = header:match('%-%-%- MOD_NAME:%s*([^\r\n]+)') or id,
                        version = header:match('%-%-%- VERSION:%s*([^\r\n]+)') or ''} end
                end
            end
        end
        if SMODS and SMODS.Mods then
            for id, mod in pairs(SMODS.Mods) do
                if type(mod) == 'table' and type(mod.path) == 'string' and mod.path:gsub('/+$', ''):match('/([^/]+)$') == dir then
                    return {id = id, name = mod.name or id, version = mod.version or ''}
                end
            end
        end
        return fallback
    end

    for _, dir in ipairs(library.bundled_dirs) do
        if fs.getInfo('mods/' .. dir, 'directory') then
            local mod = metadata(dir)
            mod.kind, mod.dir, mod.archive, mod.enabled = 'b', dir, '-', true
            mod.off_in_mods = fs.getInfo('mods/' .. dir .. '/.lovelyignore') ~= nil
            mods[mod.id] = mod
        end
    end
    for id, record in pairs(library.entries) do
        if record.kind == 'm' or mods[id] then
            local copy = {}
            for key, value in pairs(record) do copy[key] = value end
            mods[id] = copy
        end
    end

    local show, animate_open
    local function show_mod_screen(definition)
        local opening = animate_open
        animate_open = false
        local jiggle = G.ROOM.jiggle
        G.FUNCS.overlay_menu({definition = definition, config = {offset = {x = 0, y = opening and 10 or 0}}})
        if not opening then G.ROOM.jiggle = jiggle end
    end

    local function text(value, scale, colour)
        return {n = G.UIT.R, config = {align = 'cm', padding = 0.035}, nodes = {
            {n = G.UIT.T, config = {text = tostring(value), scale = scale or 0.3, colour = colour or G.C.UI.TEXT_LIGHT}}}}
    end
    local function button(label, callback, ref, width, colour)
        return UIBox_button({label = {label}, button = callback or 'nil', ref_table = ref,
            minw = width or 1.9, minh = 0.55, scale = 0.3, col = true,
            colour = colour or G.C.BLUE})
    end
    local function number_pending()
        local n = 0
        for _ in pairs(pending) do n = n + 1 end
        return n
    end
    local function change_description(action)
        return ({install = 'Install', import = 'Import', remove = 'Remove', disable = 'Disable', enable = 'Enable'})[action.op] or action.op
    end
    local function fail(message)
        busy = nil
        local file = io.open(library.root .. '/mod-manager-error.txt', 'wb')
        if file then file:write(tostring(message)); file:close() end
        status = 'Not applied: ' .. shorten(message, 90)
        if runtime and runtime.log then runtime.log('Mod manager: ' .. tostring(message)) end
        show()
    end

    local function queue_install(id, visiting)
        local entry = assert(catalog_by_id[id], 'Dependency is not in the catalog: ' .. id)
        local present = mods[entry.id]
        if present then
            if not present.enabled then pending[entry.id] = {op = 'enable', id = entry.id, name = present.name} end
            if pending[entry.id] and (pending[entry.id].op == 'remove' or pending[entry.id].op == 'disable') then pending[entry.id] = nil end
            return
        end
        assert(entry.available, entry.name .. ' must be added with the installer')
        visiting = visiting or {}
        assert(not visiting[id], 'Circular catalog dependency: ' .. id)
        visiting[id] = true
        for _, dependency in ipairs(entry.requires) do
            if dependency ~= 'Steamodded' and dependency ~= 'Lovely' then queue_install(dependency, visiting) end
        end
        visiting[id] = nil
        pending[entry.id] = {op = 'install', id = entry.id, name = entry.name, repo = entry.repo,
            ref = entry.ref, expected_id = entry.id}
    end

    local function validate_dependencies()
        local enabled = {Steamodded = true, Lovely = true}
        for id, mod in pairs(mods) do if mod.enabled then enabled[id] = true end end
        for _, action in pairs(pending) do
            if action.op == 'remove' or action.op == 'disable' then enabled[action.id] = nil
            elseif action.op ~= 'import' then enabled[action.id] = true end
        end
        for _, entry in ipairs(catalog) do
            if enabled[entry.id] then
                for _, id in ipairs(entry.requires) do
                    local dependency = catalog_by_id[id]
                    assert(enabled[dependency and dependency.id or id], entry.name .. ' requires ' .. id .. '. Keep it enabled or remove both.')
                end
            end
        end
    end

    function M.profile_busy()
        return busy ~= nil or next(pending) ~= nil
    end

    function M.profile_mods()
        local selection = {}
        for id, record in pairs(mods) do
            selection[id] = record.enabled ~= false and not record.off_in_mods
        end
        return selection
    end

    function M.queue_profile(selection)
        assert(not M.profile_busy(), 'Apply or discard pending mod changes first')
        assert(G.STAGE == G.STAGES.MAIN_MENU, 'Return to the main menu before switching mod profiles')
        for id, enabled in pairs(selection) do
            if enabled then
                assert(mods[id] or id == 'Steamodded' or id == 'Lovely', 'Install the missing mod first: ' .. id)
                assert(not (mods[id] and mods[id].off_in_mods), 'Enable this mod in its mod settings first: ' .. id)
            end
        end
        local previous = pending
        pending = {}
        local ok, err = pcall(function()
            for id, record in pairs(mods) do
                if id ~= 'Steamodded' and id ~= 'Lovely' then
                    local enabled = selection[id] == true
                    if enabled ~= (record.enabled ~= false) then
                        pending[id] = {op = enabled and 'enable' or 'disable', id = id, name = record.name or id}
                    end
                end
            end
            validate_dependencies()
        end)
        if not ok then pending = previous; error(err) end
        status = next(pending) and 'Profile queued. Review changes, then Apply & Restart.' or 'This profile is already active.'
        show()
    end

    local function finish(prepared)
        local ok, err = pcall(function()
            local next_entries = library.clone()
            for _, action in pairs(pending) do
                if action.op == 'remove' then
                    assert(mods[action.id] and mods[action.id].kind == 'm', 'Only downloaded mods can be removed')
                    next_entries[action.id] = nil
                elseif action.op == 'disable' or action.op == 'enable' then
                    local record = assert(mods[action.id])
                    assert(not protected(record), 'Steamodded cannot be disabled')
                    local copy = {}
                    for k, v in pairs(record) do copy[k] = v end
                    copy.enabled = action.op == 'enable'
                    next_entries[action.id] = copy
                end
            end
            for _, record in ipairs(prepared) do next_entries[record.id] = record end
            require('portable_loader.save_backups').create('Before mod changes')
            library.commit(next_entries)
        end)
        if not ok then fail(err); return end
        status = 'Changes saved. Restarting...'
        pending = {}
        busy = {restarting = true}
        show()
        love.event.quit('restart')
    end

    G.FUNCS.lua_natic_mod_manager = function()
        if not busy then view, page = 'Installed', 1 end
        show()
    end
    G.FUNCS.ln_mod_tab = function(e)
        if busy then return end
        view, page = e.config.ref_table.view, 1
        show()
    end
    G.FUNCS.ln_mod_page = function(e)
        if busy then return end
        page = math.max(1, page + e.config.ref_table.delta)
        show()
    end
    G.FUNCS.ln_mod_queue = function(e)
        if busy then return end
        local row = e.config.ref_table
        if pending[row.key] then pending[row.key] = nil
        else
            local before = {}
            for k, v in pairs(pending) do before[k] = v end
            local ok, err = pcall(function()
                if row.op == 'install' then queue_install(row.id)
                else pending[row.key] = {op = row.op, id = row.id, name = row.name, import = row.import} end
            end)
            if not ok then pending = before; status = shorten(err, 100) end
        end
        show()
    end
    G.FUNCS.ln_mod_clear = function()
        if busy then return end
        pending, status = {}, 'Pending changes cleared.'
        show()
    end
    G.FUNCS.ln_mod_folder = function()
        local path = (library.root .. '/imports'):gsub('[^%w/._~:%-]', function(c) return string.format('%%%02X', c:byte()) end)
        love.system.openURL('file://' .. path)
    end
    G.FUNCS.ln_mod_apply = function()
        if busy or number_pending() == 0 then return end
        if G.STAGE ~= G.STAGES.MAIN_MENU then
            status = 'Return to the main menu, then apply. Your pending choices will stay here.'
            show(); return
        end
        local ok, err = pcall(validate_dependencies)
        if not ok then status = shorten(err, 100); show(); return end
        local job = {existing = {}, installs = {}}
        for id in pairs(mods) do job.existing[id:lower()] = true end
        for _, action in pairs(pending) do
            if action.op == 'install' or action.op == 'import' then job.installs[#job.installs + 1] = action end
        end
        table.sort(job.installs, function(a, b) return a.name < b.name end)
        if #job.installs == 0 then finish({}); return end
        local started, failure = pcall(function()
            local name = 'lua_natic_mod_job_' .. os.time() .. '_' .. math.random(100000, 999999)
            local channel = love.thread.getChannel(name)
            local thread = love.thread.newThread('portable_loader/mod_worker.lua')
            busy = {thread = thread, channel = channel}
            thread:start(name, json.encode(job))
        end)
        if not started then fail(failure); return end
        status = 'Preparing changes. Please keep the game open.'
        show()
    end

    local native_mods_button = G.FUNCS.mods_button
    local manager_back, native_detail = 'lua_natic_settings', false
    local search, query, filter = {text = ''}, '', 'All'
    local browse_source, online_rows, online_page, online_more = 'Catalog', {}, 0, false
    local online_query, online_serial, last_search = '', 0, -math.huge

    local function search_online(next_page)
        if busy then return end
        local now = love.timer.getTime()
        if now - last_search < 7 then
            status = 'Please wait a few seconds before the next online search.'
            return show()
        end
        last_search = now
        local requested = next_page and online_query or search.text
        online_serial = online_serial + 1
        local channel_name = 'lua_natic_online_search_' .. online_serial
        local channel = love.thread.getChannel(channel_name)
        channel:clear()
        local thread = love.thread.newThread('portable_loader/mod_worker.lua')
        busy = {channel = channel, thread = thread, search = true, append = next_page == true}
        status = 'Searching public GitHub mods...'
        local ok, err = pcall(function()
            thread:start(channel_name, json.encode({kind = 'search', query = requested,
                page = next_page and online_page + 1 or 1}))
        end)
        if not ok then return fail(err) end
        show()
    end

    local function save_detail()
        if native_detail and G.ACTIVE_MOD_UI and SMODS and SMODS.save_mod_config then
            local ok, err = pcall(SMODS.save_mod_config, G.ACTIVE_MOD_UI)
            if not ok then status = 'Could not save mod configuration: ' .. shorten(err, 80) end
        end
        native_detail = false
        G.ACTIVE_MOD_UI = nil
    end

    local function find_live(id)
        if not SMODS then return nil end
        if SMODS.Mods and SMODS.Mods[id] then return SMODS.Mods[id] end
        for _, mod in pairs(SMODS.mod_list or {}) do
            if mod.id == id then return mod end
        end
    end

    local function author_text(author)
        if type(author) == 'table' then
            local names = {}
            for _, name in ipairs(author) do names[#names + 1] = tostring(name) end
            return table.concat(names, ', ')
        end
        return type(author) == 'string' and author or ''
    end

    local function enrich(row)
        local entry = catalog_by_id[row.id]
        row.live = find_live(row.id)
        local live = row.live
        row.name = tostring(row.name or (live and live.name) or row.id or 'Mod')
        row.version = tostring((live and live.version) or row.version or '')
        row.author = author_text((live and live.author) or (entry and entry.author))
        row.repo = entry and entry.repo
        row.description = (live and live.description) or (entry and entry.description) or row.description or ''
        row.dependencies = (live and live.dependencies) or (entry and entry.requires) or {}
        row.source = row.source or 'Bundled'
        row.state, row.badge = row.state or 'installed', row.badge or 'Installed'
        if live then
            if live.disabled or live.lovely_ignored or live.blacklisted then
                row.state, row.badge = 'disabled', 'Disabled in Steamodded'
                if row.op ~= 'enable' and not row.locked then
                    row.action, row.action_callback = 'Steamodded', 'ln_mod_steamodded'
                end
            elseif live.can_load == false then
                row.state, row.badge = 'issue', 'Load issue'
            elseif live.can_load then
                row.state, row.badge = 'active', 'Active'
            end
        end
        local record = mods[row.id]
        if record and (record.enabled == false or record.off_in_mods) then
            row.state, row.badge = 'disabled', 'Disabled'
        end
        row.queued = pending[row.key] ~= nil
        if row.queued then row.badge = change_description(pending[row.key]) .. ' queued' end
        return row
    end

    G.FUNCS.lua_natic_mod_manager = function()
        if not busy then
            save_detail()
            manager_back, view, page = 'lua_natic_settings', 'Installed', 1
            search.text, query, filter = '', '', 'All'
            animate_open = true
        end
        show()
    end

    G.FUNCS.mods_button = function(e)
        if busy then return show() end
        if native_detail then save_detail(); return show() end
        if preferences.use_smods_mod_view and native_mods_button then
            return native_mods_button(e)
        end
        manager_back = G.OVERLAY_MENU and 'options' or 'exit_overlay_menu'
        view, page, search.text, query, filter = 'Installed', 1, '', '', 'All'
        animate_open = true
        show()
    end

    G.FUNCS.ln_mod_close = function(e)
        if busy then return end
        save_detail()
        if SMODS then SMODS.IN_MODS_TAB = false end
        local back = G.FUNCS[manager_back] or G.FUNCS.exit_overlay_menu
        if back then back(e) end
    end

    G.FUNCS.ln_mod_return = function()
        save_detail()
        show()
    end

    G.FUNCS.ln_mod_steamodded = function(e)
        if busy then return end
        save_detail()
        if native_mods_button then native_mods_button(e) end
    end

    local function open_detail(e, config)
        if busy then return end
        local row = e.config.ref_table
        local live = row.live or find_live(row.id)
        save_detail()
        if live and type(create_UIBox_mods) == 'function' then
            G.ACTIVE_MOD_UI = live
            SMODS.LAST_SELECTED_MOD_TAB = config and 'config' or 'mod_desc'
            SMODS.IN_MODS_TAB = true
            local ok, definition = pcall(create_UIBox_mods)
            if not ok then
                G.ACTIVE_MOD_UI = nil
                status = 'Could not open mod details: ' .. shorten(definition, 90)
                return show()
            end
            native_detail = true
            G.SETTINGS.paused = true
            show_mod_screen(definition)
        else
            show_mod_screen(ui.details(row))
        end
    end
    G.FUNCS.ln_mod_details = function(e) open_detail(e, false) end
    G.FUNCS.ln_mod_config = function(e) open_detail(e, true) end
    G.FUNCS.ln_mod_repository = function(e)
        local repo = e.config.ref_table.repo
        if type(repo) == 'string' and repo:match('^[%w_.%-]+/[%w_.%-]+$') then
            love.system.openURL('https://github.com/' .. repo)
        end
    end
    G.FUNCS.ln_mod_search = function()
        if busy then return end
        if view == 'Browse' and browse_source == 'Online' then return search_online(false) end
        query, page = search.text:lower():match('^%s*(.-)%s*$'), 1
        show()
    end
    G.FUNCS.ln_mod_search_clear = function()
        if busy then return end
        if view == 'Browse' and browse_source == 'Online' then
            online_rows, online_page, online_more, online_query = {}, 0, false, ''
            status = 'Enter a mod name or owner/repository, then choose Find.'
        end
        search.text, query, page = '', '', 1
        show()
    end
    G.FUNCS.ln_mod_source = function(e)
        if busy then return end
        browse_source, page, filter, query, search.text = e.config.ref_table.source, 1, 'All', '', ''
        status = browse_source == 'Online' and 'Find a mod name or owner/repository. Empty search browses Balatro mods.' or ''
        show()
    end
    G.FUNCS.ln_mod_more = function()
        if online_more and not busy then search_online(true) end
    end
    G.FUNCS.ln_mod_filter = function()
        if busy then return end
        local options = view == 'Browse' and {'All', 'Available', 'Installed', 'Installer only'}
            or {'All', 'Active', 'Disabled', 'Issues'}
        local index = 1
        for i, option in ipairs(options) do if option == filter then index = i % #options + 1 end end
        filter, page = options[index], 1
        show()
    end
    G.FUNCS.ln_mod_tab = function(e)
        if busy then return end
        view, page = e.config.ref_table.view, 1
        search.text, query, filter = '', '', 'All'
        show()
    end

    show = function()
        local rows, seen = {}, {}
        if view == 'Installed' then
            for id, mod in pairs(mods) do
                local disabled = mod.enabled == false or mod.off_in_mods
                local op = disabled and 'enable' or (mod.kind == 'm' and 'remove' or 'disable')
                local locked = protected(mod)
                rows[#rows + 1] = enrich({key = id, id = id, name = mod.name or id,
                    version = mod.version, source = mod.kind == 'm' and 'Installed in game' or 'Bundled',
                    detail = disabled and 'Disabled' or '', op = op, locked = locked,
                    action = locked and 'Required' or change_description({op = op})})
                seen[id] = true
            end
            for _, mod in pairs(SMODS and SMODS.mod_list or {}) do
                if mod.id and not seen[mod.id] then
                    rows[#rows + 1] = enrich({key = mod.id, id = mod.id, name = mod.name,
                        source = 'External', action = 'Steamodded', action_callback = 'ln_mod_steamodded',
                        locked = false})
                end
            end
        elseif view == 'Browse' and browse_source == 'Online' then
            for _, entry in ipairs(online_rows) do
                local known
                for _, candidate in ipairs(catalog) do
                    if candidate.repo:lower() == entry.repo:lower() then known = candidate; break end
                end
                local id = known and known.id or ('github:' .. entry.repo:lower())
                if not known then
                    catalog_by_id[id] = {id = id, name = entry.name, repo = entry.repo, ref = entry.ref,
                        available = true, requires = {'Steamodded'}, author = entry.author,
                        description = entry.description .. '\nExternal mod: compatibility and dependencies are not guaranteed. Downloads use the repository default branch.'}
                end
                local existing = mods[id] or find_live(id)
                local available = not known or known.available
                local row = enrich({key = id, id = id, name = entry.name, version = entry.ref,
                    source = 'GitHub / untested', op = 'install', locked = existing ~= nil or not available,
                    action = existing and 'Installed' or (available and 'Install' or 'Installer only'),
                    badge = existing and 'Installed' or (available and 'Untested / ' .. entry.stars .. ' stars' or 'Installer only'),
                    state = existing and 'installed' or 'available', detail = entry.repo})
                rows[#rows + 1] = row
            end
        elseif view == 'Browse' then
            for _, entry in ipairs(catalog) do
                local existing = mods[entry.id] or find_live(entry.id)
                rows[#rows + 1] = enrich({key = entry.id, id = entry.id, name = entry.name or entry.id,
                    version = entry.version or entry.ref, source = 'Catalog', op = 'install',
                    locked = existing ~= nil or not entry.available,
                    action = existing and 'Installed' or (entry.available and 'Install' or 'Installer only'),
                    badge = existing and 'Installed' or (entry.available and 'Available' or 'Installer only'),
                    state = existing and 'installed' or 'available',
                    detail = entry.private and 'Private repository' or '',
                    description = not entry.available and 'Install this mod with the Lua-natic installer.' or ''})
            end
        elseif view == 'Imports' then
            for _, name in ipairs(fs.getDirectoryItems(library.mountpoint .. '/imports')) do
                if name:lower():match('%.zip$') and fs.getInfo(library.mountpoint .. '/imports/' .. name, 'file') then
                    rows[#rows + 1] = enrich({key = 'import:' .. name, name = name, import = name,
                        source = 'Local ZIP', op = 'import', action = 'Install', badge = 'Not installed',
                        description = 'Only install mods you trust. External mods may not be compatible with Lua-natic.'})
                end
            end
        else
            for key, change in pairs(pending) do
                rows[#rows + 1] = enrich({key = key, id = change.id, name = change.name or change.id or key,
                    source = 'Pending change', op = change.op, import = change.import,
                    detail = change_description(change), action = 'Undo change'})
            end
        end
        local visible = {}
        for _, row in ipairs(rows) do
            local haystack = (row.name .. ' ' .. (row.id or '') .. ' ' .. row.author):lower()
            local matches = (view == 'Browse' and browse_source == 'Online') or query == '' or haystack:find(query, 1, true)
            if view == 'Installed' then
                matches = matches and (filter == 'All' or (filter == 'Active' and row.state == 'active')
                    or (filter == 'Disabled' and row.state == 'disabled') or (filter == 'Issues' and row.state == 'issue'))
            elseif view == 'Browse' then
                local entry = catalog_by_id[row.id]
                local existing = mods[row.id] or row.live
                matches = matches and (filter == 'All' or (filter == 'Installed' and existing)
                    or (filter == 'Available' and not existing and entry and entry.available)
                    or (filter == 'Installer only' and not existing and entry and not entry.available))
            end
            if matches then visible[#visible + 1] = row end
        end
        table.sort(visible, function(a, b) return a.name:lower() < b.name:lower() end)
        local os_name = love.system.getOS()
        local per_page = (os_name == 'iOS' or os_name == 'Android') and 4 or 9
        local pages = math.max(1, math.ceil(#visible / per_page))
        page = math.max(1, math.min(page, pages))
        G.SETTINGS.paused = true
        if SMODS then SMODS.IN_MODS_TAB = false end
        show_mod_screen(ui.render({view = view, page = page, pages = pages,
            per_page = per_page, rows = visible, search = search, filter = filter,
            pending_count = number_pending(), version = '0.2.13', status = status, busy = busy ~= nil,
            browse_source = browse_source, online_more = online_more}))
    end

    local update = love.update
    love.update = function(dt, ...)
        if update then update(dt, ...) end
        if busy and busy.channel then
            local message = busy.channel:pop()
            if message then
                local ok, event = pcall(json.decode, message)
                if not ok then fail(event)
                elseif event.kind == 'error' then fail(event.message)
                elseif event.kind == 'search_results' then
                    if not busy.append then online_rows, page = {}, 1 end
                    local seen = {}
                    for _, entry in ipairs(online_rows) do seen[entry.repo:lower()] = true end
                    for _, entry in ipairs(event.result.rows) do
                        if not seen[entry.repo:lower()] then
                            online_rows[#online_rows + 1] = entry
                            seen[entry.repo:lower()] = true
                        end
                    end
                    online_page, online_more, online_query = event.result.page, event.result.has_more, event.result.query
                    busy = nil
                    status = #online_rows == 0 and 'No results. Try owner/repository for a specific public mod.'
                        or 'GitHub results are untested. Check the repository for dependencies before installing.'
                    show()
                elseif event.kind == 'ready' then finish(event.entries)
                else status = event.message; show() end
            end
        end
    end
    local threaderror = love.threaderror
    love.threaderror = function(thread, err)
        if busy and thread == busy.thread then fail(err); return end
        if threaderror then return threaderror(thread, err) end
        error(err)
    end
    local filedropped = love.filedropped
    love.filedropped = function(file)
        if not file:getFilename():lower():match('%.zip$') then
            if filedropped then return filedropped(file) end
            return
        end
        if busy then return end
        local ok, message = pcall(function()
            assert(file:open('r'))
            local contents = file:read(128 * 1024 * 1024 + 1)
            file:close()
            assert(contents and #contents <= 128 * 1024 * 1024, 'ZIP exceeds the 128 MiB import limit')
            return library.import_zip(contents)
        end)
        if not ok then pcall(function() file:close() end); status = shorten(message, 100)
        else status = 'ZIP imported. Select Install to add it to pending changes.' end
        view, page = 'Imports', 1
        show()
    end
end

return M
