-- Optional layout layer. The original menu factory remains the classic view.
local M = {preferences = {classic = false}}
local path = 'portable_loader/main_menu.cfg'
local saved = love.filesystem.read(path)
M.preferences.classic = saved and saved:match('classic=true') ~= nil or false

local function actions(node, found)
    if type(node) ~= 'table' then return end
    if node.config and node.config.button and node.config.button ~= 'nil' then
        found[#found + 1] = node.config
        return
    end
    for _, child in ipairs(node.nodes or {}) do actions(child, found) end
end

local function collect(node, result)
    local found = {}
    actions(node, found)
    if #found == 1 then
        result[#result + 1] = {node = node, action = found[1]}
    elseif #found > 1 then
        for _, child in ipairs(node.nodes or {}) do collect(child, result) end
    end
end

local function size_button(node, width, height, scale)
    local config = node.config or {}
    -- Keep callbacks, IDs, badges, colours and controller metadata from mods.
    if config.minw then config.minw = width end
    if config.maxw then config.maxw = width end
    if config.minh then config.minh = height end
    if node.n == G.UIT.T and type(config.scale) == 'number' then
        config.scale = math.min(config.scale, scale)
    end
    for _, child in ipairs(node.nodes or {}) do size_button(child, width, height, scale) end
end

local function redesign(definition)
    local column = definition and definition.nodes and definition.nodes[1]
    local panel = column and column.nodes and column.nodes[1]
    if not panel or not panel.nodes then return definition end
    local buttons = {}
    for _, node in ipairs(panel.nodes) do collect(node, buttons) end
    local play, collection, mods, secondary = nil, nil, nil, {}
    for _, item in ipairs(buttons) do
        local action = item.action
        if not play and (action.id == 'main_menu_play' or action.button == 'setup_run' or action.button == 'start_run') then
            play = item
        elseif not collection and (action.id == 'collection_button' or action.button == 'your_collection') then
            collection = item
        elseif not mods and action.button == 'mods_button' then
            mods = item
        else secondary[#secondary + 1] = item end
    end
    -- A replacement menu from another mod may use a different hierarchy.
    if not play or not collection then return definition end
    local mobile = love.system.getOS() == 'iOS' or love.system.getOS() == 'Android'
    local play_width, collection_width, mods_width = mobile and 4.0 or 4.4, mobile and 3.4 or 3.65, mobile and 2.8 or 3.0
    local primary = {}
    local function add(item, width, height, scale, target)
        size_button(item.node, width, height, scale)
        target[#target + 1] = {n = G.UIT.C, config = {align = 'cm', padding = 0.055}, nodes = {item.node}}
    end
    add(play, play_width, 1.12, 0.7, primary)
    add(collection, collection_width, 1.12, 0.44, primary)
    if mods then add(mods, mods_width, 1.12, 0.48, primary) end
    local width = play_width + collection_width + (mods and mods_width or 0) + #primary * 0.11
    local rows = {
        {n = G.UIT.R, config = {align = 'cm', padding = 0.035}, nodes = {
            {n = G.UIT.B, config = {w = width, h = 0.035, colour = G.C.ORANGE}},
        }},
        {n = G.UIT.R, config = {align = 'cm', padding = 0.025}, nodes = primary},
    }
    -- Additional mod buttons flow into secondary rows instead of disappearing.
    for first = 1, #secondary, 3 do
        local count = math.min(3, #secondary - first + 1)
        local row = {}
        local button_width = math.min(3.3, (width - count * 0.11) / count)
        for i = first, first + count - 1 do add(secondary[i], button_width, 0.62, 0.37, row) end
        rows[#rows + 1] = {n = G.UIT.R, config = {align = 'cm', padding = 0.025}, nodes = row}
    end
    panel.config = panel.config or {}
    panel.config.align, panel.config.padding = 'cm', 0.1
    panel.config.r, panel.config.emboss, panel.config.colour = 0.14, 0.07, G.C.L_BLACK
    panel.nodes = {{n = G.UIT.C, config = {align = 'cm'}, nodes = rows}}
    return definition
end

function M.refresh()
    if not G.STAGES or G.STAGE ~= G.STAGES.MAIN_MENU or not G.MAIN_MENU_UI then return end
    local old = G.MAIN_MENU_UI
    local config = {}
    for key, value in pairs(old.config or {}) do config[key] = value end
    config.align, config.major, config.bond = config.align or 'bmi', config.major or G.ROOM_ATTACH, config.bond or 'Weak'
    local offset = old.alignment and old.alignment.offset or {x = 0, y = 0}
    config.offset = {x = offset.x or 0, y = offset.y or 0}
    local visible = old.states.visible
    local replacement = UIBox({definition = create_UIBox_main_menu_buttons(), config = config})
    replacement.states.visible = visible
    if G.collection_alert then G.collection_alert:remove(); G.collection_alert = nil end
    old:remove()
    G.MAIN_MENU_UI = replacement
end

function M.save()
    local ok, err = love.filesystem.createDirectory('portable_loader')
    if ok then ok, err = love.filesystem.write(path, 'classic=' .. tostring(M.preferences.classic) .. '\n') end
    if not ok then print('Lua-natic: could not save menu preference: ' .. tostring(err)) end
    M.refresh()
end

function M.install()
    if M.installed or type(create_UIBox_main_menu_buttons) ~= 'function' then return end
    M.installed = true
    local original = create_UIBox_main_menu_buttons
    create_UIBox_main_menu_buttons = function(...)
        local definition = original(...)
        if M.preferences.classic then return definition end
        return redesign(definition)
    end
    M.refresh()
end

return M
