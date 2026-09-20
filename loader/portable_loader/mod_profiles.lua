local M = {}
local store = require('portable_loader.user_data')
local manager = require('portable_loader.mod_manager')
local filename = 'mod-profiles.json'
local profiles, load_error, installed
local page, selected, status = 1, nil, ''
local draft = {name = ''}

local function load_profiles()
    if profiles then return end
    local ok, result = pcall(function()
        local data = store.read_json(filename)
        if not data then return {format = 1, entries = {}} end
        assert(data.format == 1 and type(data.entries) == 'table', 'Unsupported profile file')
        assert(#data.entries <= 20, 'Too many profiles')
        local ids = {}
        for _, entry in ipairs(data.entries) do
            assert(type(entry.id) == 'string' and not ids[entry.id], 'Invalid profile ID')
            assert(type(entry.name) == 'string' and #entry.name <= 32, 'Invalid profile name')
            assert(type(entry.mods) == 'table', 'Invalid mod selection')
            ids[entry.id] = true
            for id, enabled in pairs(entry.mods) do
                assert(type(id) == 'string' and type(enabled) == 'boolean', 'Invalid mod selection')
            end
        end
        return data
    end)
    if ok then profiles = result else load_error = tostring(result) end
end

local function entry_by_id(id)
    for index, entry in ipairs(profiles.entries) do
        if entry.id == id then return entry, index end
    end
    error('Profile no longer exists')
end

local function edit(callback)
    assert(profiles and not load_error, load_error or 'Profiles unavailable')
    local json = require('portable_loader.mod_json')
    local previous = json.encode(profiles)
    local ok, err = pcall(function()
        callback()
        store.write_json(filename, profiles)
    end)
    if not ok then profiles = json.decode(previous); error(err) end
end

local function profile_name(ignore_id)
    local name = tostring(draft.name or ''):gsub('^%s+', ''):gsub('%s+$', '')
    assert(#name > 0 and #name <= 32 and not name:find('%c'), 'Enter a name (up to 32 characters)')
    for _, entry in ipairs(profiles.entries) do
        assert(entry.id == ignore_id or entry.name:lower() ~= name:lower(), 'That profile name is already used')
    end
    return name
end

local function current_mods()
    assert(not manager.profile_busy(), 'Apply or discard pending mod changes first')
    return manager.profile_mods()
end

local function text_row(text, scale, colour)
    return {n = G.UIT.R, config = {align = 'cm', padding = 0.07}, nodes = {
        {n = G.UIT.T, config = {text = text, scale = scale or 0.35, colour = colour or G.C.UI.TEXT_LIGHT}},
    }}
end

local function button(label, action, colour)
    return {n = G.UIT.R, config = {align = 'cm', padding = 0.07}, nodes = {
        UIBox_button({label = {label}, button = action, minw = 5.8, minh = 0.52,
            scale = 0.34, colour = colour or G.C.BLUE}),
    }}
end

local function screen(contents, back)
    if status ~= '' then contents[#contents + 1] = text_row(status:sub(1, 80), 0.26, G.C.GOLD) end
    G.SETTINGS.paused = true
    G.FUNCS.overlay_menu({definition = create_UIBox_generic_options({
        back_func = back or 'lua_natic_mod_profiles', contents = contents,
    })})
end

local function guarded(callback, next_screen)
    local ok, err = pcall(callback)
    if not ok then status = tostring(err):gsub('^.-:%d+: ', '') end
    if next_screen then next_screen() end
end

function M.install()
    if installed then return end
    installed = true
    G.FUNCS.lua_natic_mod_profiles = function()
        load_profiles()
        local rows = {text_row('Mod profiles', 0.6), text_row('Save and switch your enabled mods.', 0.3)}
        if load_error then
            rows[#rows + 1] = text_row('Could not read profiles. Your file has not been changed.', 0.27, G.C.RED)
            status = load_error
        else
            rows[#rows + 1] = button('Save current selection...', 'ln_profile_new', G.C.GREEN)
            page = math.max(1, math.min(page, math.max(1, math.ceil(#profiles.entries / 3))))
            for index = (page - 1) * 3 + 1, math.min(page * 3, #profiles.entries) do
                local entry = profiles.entries[index]
                local id = entry.id
                local action = 'ln_profile_open_' .. index
                G.FUNCS[action] = function()
                    selected, status = id, ''
                    G.FUNCS.ln_profile_details()
                end
                rows[#rows + 1] = button(entry.name, action)
            end
            if #profiles.entries == 0 then rows[#rows + 1] = text_row('No saved profiles yet.', 0.32) end
            if #profiles.entries > 3 then
                rows[#rows + 1] = {n = G.UIT.R, config = {align = 'cm', padding = 0.06}, nodes = {
                    UIBox_button({label = {'<'}, button = 'ln_profile_prev', minw = 0.7, minh = 0.5}),
                    {n = G.UIT.T, config = {text = '  ' .. page .. ' / ' .. math.ceil(#profiles.entries / 3) .. '  ', scale = 0.3, colour = G.C.WHITE}},
                    UIBox_button({label = {'>'}, button = 'ln_profile_next', minw = 0.7, minh = 0.5}),
                }}
            end
            rows[#rows + 1] = text_row('Switching queues changes for Apply & Restart.', 0.27)
        end
        screen(rows, 'lua_natic_preferences')
    end
    G.FUNCS.ln_profile_prev = function() page = math.max(1, page - 1); G.FUNCS.lua_natic_mod_profiles() end
    G.FUNCS.ln_profile_next = function() page = page + 1; G.FUNCS.lua_natic_mod_profiles() end
    G.FUNCS.ln_profile_details = function()
        local entry = entry_by_id(selected)
        local count = 0
        for _, enabled in pairs(entry.mods) do if enabled then count = count + 1 end end
        screen({text_row(entry.name, 0.5), text_row(count .. ' enabled mods', 0.32),
            button('Use profile', 'ln_profile_use', G.C.GREEN),
            button('Rename', 'ln_profile_rename'),
            button('Replace with current selection...', 'ln_profile_replace_prompt', G.C.ORANGE),
            button('Delete profile...', 'ln_profile_delete_prompt', G.C.RED),
            text_row('Profiles do not move or replace your game saves.', 0.26)})
    end
    local function name_screen()
        screen({text_row(selected and 'Rename profile' or 'Save mod profile', 0.5),
            {n = G.UIT.R, config = {align = 'cm', padding = 0.15}, nodes = {
                create_text_input({ref_table = draft, ref_value = 'name', max_length = 32,
                    prompt_text = 'Profile name', extended_corpus = true, w = 4.8, colour = G.C.BLACK}),
            }}, button('Save', 'ln_profile_save', G.C.GREEN)})
    end
    G.FUNCS.ln_profile_new = function() selected, draft.name, status = nil, '', ''; name_screen() end
    G.FUNCS.ln_profile_rename = function() draft.name, status = entry_by_id(selected).name, ''; name_screen() end
    G.FUNCS.ln_profile_save = function()
        guarded(function()
            local name = profile_name(selected)
            local selection = not selected and current_mods() or nil
            edit(function()
                if selected then entry_by_id(selected).name = name
                else
                    assert(#profiles.entries < 20, 'You can save up to 20 profiles')
                    profiles.entries[#profiles.entries + 1] = {
                        id = tostring(os.time()) .. '-' .. tostring(math.random(100000, 999999)), name = name, mods = selection,
                    }
                end
            end)
            status = 'Profile saved.'
        end, G.FUNCS.lua_natic_mod_profiles)
    end
    G.FUNCS.ln_profile_use = function()
        local ok, err = pcall(manager.queue_profile, entry_by_id(selected).mods)
        if not ok then status = tostring(err):gsub('^.-:%d+: ', ''); G.FUNCS.ln_profile_details() end
    end
    G.FUNCS.ln_profile_replace_prompt = function()
        status = ''
        screen({text_row('Replace this mod selection?', 0.45), text_row(entry_by_id(selected).name, 0.35),
            button('Replace', 'ln_profile_replace', G.C.ORANGE)}, 'ln_profile_details')
    end
    G.FUNCS.ln_profile_replace = function()
        guarded(function()
            local selection = current_mods()
            edit(function() entry_by_id(selected).mods = selection end)
            status = 'Profile updated.'
        end, G.FUNCS.ln_profile_details)
    end
    G.FUNCS.ln_profile_delete_prompt = function()
        status = ''
        screen({text_row('Delete this profile?', 0.45), text_row(entry_by_id(selected).name, 0.35),
            text_row('Your installed mods and saves will stay untouched.', 0.26),
            button('Delete profile', 'ln_profile_delete', G.C.RED)}, 'ln_profile_details')
    end
    G.FUNCS.ln_profile_delete = function()
        guarded(function()
            edit(function() local _, index = entry_by_id(selected); table.remove(profiles.entries, index) end)
            selected, status = nil, 'Profile deleted.'
        end, G.FUNCS.lua_natic_mod_profiles)
    end
end

return M
