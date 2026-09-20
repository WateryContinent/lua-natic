-- Native Balatro nodes; no separate drawing or touch-input layer.
local M = {}

local function short(value, length)
    value = tostring(value or ''):gsub('[%c]', ' ')
    return #value > length and value:sub(1, length - 3) .. '...' or value
end

local function label(value, scale, colour, align, width)
    return {n = G.UIT.R, config = {align = align or 'cm', padding = 0.025}, nodes = {
        {n = G.UIT.T, config = {text = tostring(value or ''), scale = scale or 0.3,
            colour = colour or G.C.UI.TEXT_LIGHT, shadow = true, maxw = width}}}}
end

local function button(value, callback, reference, width, colour, height)
    return UIBox_button({label = {value}, button = callback or 'nil', ref_table = reference,
        minw = width or 1.8, minh = height or 0.45, scale = 0.28, col = true,
        colour = callback and (colour or G.C.BOOSTER) or G.C.UI.BACKGROUND_INACTIVE})
end

local function icon(row, size)
    local mod = row.live
    local ok, sprite = pcall(function()
        local atlas = SMODS.get_atlas(mod and mod.prefix and (mod.prefix .. '_modicon') or 'modicon')
            or SMODS.get_atlas('modicon')
        if not atlas then return nil end
        local ratio = (atlas.px or 1) / math.max(1, atlas.py or 1)
        local w, h = size, size
        if ratio > 1 then h = h / ratio else w = w * ratio end
        local result = SMODS.create_sprite(0, 0, w, h, atlas, {x = 0, y = 0})
        for _, key in ipairs({'drag', 'hover', 'click', 'collide'}) do
            if result.states[key] then result.states[key].can = false end
        end
        return result
    end)
    if ok and sprite then return {n = G.UIT.O, config = {object = sprite}} end
    return {n = G.UIT.C, config = {align = 'cm', minw = size, minh = size, r = 0.1,
        colour = G.C.BOOSTER}, nodes = {label(short(row.name, 2):upper(), 0.4)}}
end

local function tile(row, busy, width)
    local queued = row.queued
    local colour = row.state == 'issue' and mix_colours(G.C.RED, G.C.L_BLACK, 0.55)
        or row.state == 'disabled' and G.C.UI.BACKGROUND_INACTIVE
        or mix_colours(G.C.UI.TEXT_DARK, {0.7, 0.8, 0.9, 1}, 0.8)
    local status_colour = queued and G.C.ORANGE or row.state == 'issue' and G.C.RED
        or row.state == 'active' and G.C.GREEN or G.C.UI.TEXT_LIGHT
    local info_width = width - 1.35
    local details = {n = G.UIT.R, config = {align = 'cm', minw = width - 0.1, minh = 1.08,
        r = 0.1, colour = colour, padding = 0.06, shadow = true, hover = not busy,
        button = not busy and 'ln_mod_details' or nil, ref_table = row}, nodes = {
        {n = G.UIT.C, config = {align = 'cm', minw = 1.05}, nodes = {icon(row, 0.86)}},
        {n = G.UIT.C, config = {align = 'cl', minw = info_width, maxw = info_width}, nodes = {
            label(short(row.name, 23), 0.31, nil, 'cl', info_width),
            label(short(row.version or row.detail, 30), 0.23, {1, 1, 1, 0.8}, 'cl', info_width),
            label(short(row.author ~= '' and ('By: ' .. row.author) or row.source, 30), 0.22, nil, 'cl', info_width),
            label(short(row.badge, 32), 0.21, status_colour, 'cl', info_width),
        }},
    }}
    local action = not busy and (queued or not row.locked) and (row.action_callback or 'ln_mod_queue') or nil
    local config = not busy and row.live and row.live.can_load and type(row.live.config_tab) == 'function'
    return {n = G.UIT.C, config = {align = 'cm', padding = 0.045, r = 0.1,
        colour = queued and mix_colours(G.C.ORANGE, G.C.L_BLACK, 0.5) or G.C.L_BLACK}, nodes = {
        details,
        {n = G.UIT.R, config = {align = 'cm', padding = 0.045}, nodes = {
            button(queued and 'Undo change' or row.action, action, row, width - 1.36,
                queued and G.C.ORANGE or row.op == 'remove' and G.C.RED or G.C.BOOSTER, 0.4),
            button('Config', config and 'ln_mod_config' or nil, row, 1.16, G.C.BLUE, 0.4),
        }},
    }}
end

function M.render(model)
    local mobile = love.system.getOS() == 'iOS' or love.system.getOS() == 'Android'
    local columns, row_count, tile_width = mobile and 2 or 3, mobile and 2 or 3, 4.3
    local width = columns * (tile_width + 0.22)
    local tabs = {}
    for _, name in ipairs({'Installed', 'Browse', 'Imports', 'Pending'}) do
        local title = name == 'Pending' and ('Pending (' .. model.pending_count .. ')') or name
        tabs[#tabs + 1] = button(title, not model.busy and 'ln_mod_tab' or nil, {view = name},
            mobile and 2.05 or 2.35, name == model.view and G.C.BLUE or G.C.BOOSTER, 0.55)
    end
    local contents = {
        {n = G.UIT.R, config = {align = 'cm', padding = 0.06}, nodes = {
            {n = G.UIT.C, config = {align = 'cm'}, nodes = {label('Lua-natic Mods', 0.46)}},
            {n = G.UIT.C, config = {align = 'cm', padding = 0.12}, nodes = {label(model.version, 0.24, {1, 1, 1, 0.6})}},
        }},
        {n = G.UIT.R, config = {align = 'cm', padding = 0.06}, nodes = tabs},
    }
    local online = model.view == 'Browse' and model.browse_source == 'Online'
    if model.view == 'Browse' then
        contents[#contents + 1] = {n = G.UIT.R, config = {align = 'cm', padding = 0.055}, nodes = {
            button('Catalog', not model.busy and 'ln_mod_source' or nil, {source = 'Catalog'}, 2.2,
                not online and G.C.BLUE or G.C.BOOSTER),
            button('Online / GitHub', not model.busy and 'ln_mod_source' or nil, {source = 'Online'}, 2.8,
                online and G.C.BLUE or G.C.BOOSTER),
            button('More results', online and model.online_more and not model.busy and 'ln_mod_more' or nil, nil, 2.3),
        }}
    end
    local tools = {}
    if not model.busy then
        tools[#tools + 1] = create_text_input({ref_table = model.search, ref_value = 'text',
            prompt_text = online and 'Name or owner/repo' or 'Search mods', max_length = online and 100 or 24, w = 2.5, h = 0.4, text_scale = 0.28})
        tools[#tools + 1] = button('Find', 'ln_mod_search', nil, 0.9)
        tools[#tools + 1] = button('Clear', 'ln_mod_search_clear', nil, 0.9)
    end
    if model.view == 'Installed' or model.view == 'Browse' then
        tools[#tools + 1] = button(model.filter, not model.busy and 'ln_mod_filter' or nil, nil, 1.7)
    elseif model.view == 'Imports' then
        tools[#tools + 1] = button('Rescan', not model.busy and 'ln_mod_tab' or nil, {view = 'Imports'}, 1.7)
    end
    tools[#tools + 1] = button('Steamodded', not model.busy and 'ln_mod_steamodded' or nil, nil, 1.9)
    contents[#contents + 1] = {n = G.UIT.R, config = {align = 'cm', padding = 0.055}, nodes = tools}

    local grid = {}
    local first = (model.page - 1) * model.per_page + 1
    for y = 0, row_count - 1 do
        local nodes = {}
        for x = 0, columns - 1 do
            local row = model.rows[first + y * columns + x]
            if row then nodes[#nodes + 1] = tile(row, model.busy, tile_width)
            else nodes[#nodes + 1] = {n = G.UIT.C, config = {minw = tile_width + 0.09, minh = 1.6}, nodes = {}} end
        end
        grid[#grid + 1] = {n = G.UIT.R, config = {align = 'cl', padding = 0.045}, nodes = nodes}
    end
    if #model.rows == 0 then
        grid = {{n = G.UIT.R, config = {align = 'cm', minh = row_count * 1.68}, nodes = {
            label(model.view == 'Imports' and 'Add a mod ZIP to the imports folder, then rescan.' or (online and 'Search public GitHub mods above.' or 'No mods match this view.'), 0.3)}}}
    end
    contents[#contents + 1] = {n = G.UIT.R, config = {align = 'cm', minw = width, r = 0.1,
        colour = G.C.BLACK, padding = 0.06}, nodes = {
        {n = G.UIT.C, config = {align = 'cm'}, nodes = grid},
    }}
    contents[#contents + 1] = {n = G.UIT.R, config = {align = 'cm', padding = 0.05}, nodes = {
        button('<', not model.busy and model.page > 1 and 'ln_mod_page' or nil, {delta = -1}, 0.7),
        {n = G.UIT.C, config = {align = 'cm', minw = 3.4}, nodes = {
            label('Page ' .. model.page .. '/' .. model.pages .. '  -  ' .. #model.rows .. ' mods', 0.27)}},
        button('>', not model.busy and model.page < model.pages and 'ln_mod_page' or nil, {delta = 1}, 0.7),
        model.view == 'Imports' and not mobile and button('Open folder', 'ln_mod_folder', nil, 2) or nil,
    }}
    contents[#contents + 1] = label('Install only mods you trust. External mods may not work.', 0.23, {1, 1, 1, 0.65})
    contents[#contents + 1] = label(short(model.status ~= '' and model.status or 'Choose changes, then apply them together from the main menu.',
        mobile and 74 or 106), 0.25, model.busy and G.C.ORANGE or G.C.UI.TEXT_LIGHT)
    contents[#contents + 1] = {n = G.UIT.R, config = {align = 'cm', padding = 0.06}, nodes = {
        button('Clear changes', not model.busy and model.pending_count > 0 and 'ln_mod_clear' or nil, nil, 2.3, G.C.RED, 0.52),
        button(model.busy and 'Working...' or 'Apply changes & restart',
            not model.busy and model.pending_count > 0 and 'ln_mod_apply' or nil, nil, 5.2, G.C.ORANGE, 0.52),
    }}
    return create_UIBox_generic_options({contents = contents, minw = width, padding = 0.1,
        back_func = 'ln_mod_close', no_back = model.busy})
end

function M.details(row)
    local lines, line = {}, ''
    for word in tostring(row.description or 'No description supplied.'):gmatch('%S+') do
        if #line + #word > 64 then lines[#lines + 1] = line; line = '' end
        line = line == '' and word or line .. ' ' .. word
    end
    if line ~= '' then lines[#lines + 1] = line end
    local content = {
        {n = G.UIT.R, config = {align = 'cm', padding = 0.1}, nodes = {icon(row, 1.2)}},
        label(short(row.name, 42), 0.45),
        label(short((row.version or '') .. ' / ' .. (row.source or ''), 65), 0.27),
        label(short(row.author ~= '' and ('By: ' .. row.author) or '', 65), 0.27),
        label(row.badge, 0.28, G.C.ORANGE),
    }
    for i = 1, math.min(6, #lines) do content[#content + 1] = label(short(lines[i], 64), 0.28) end
    if #lines > 6 then content[#content + 1] = label('More information is available on the repository page.', 0.25) end
    content[#content + 1] = label(short('ID: ' .. tostring(row.id or 'Read when imported'), 65), 0.25)
    if row.dependencies and #row.dependencies > 0 then
        content[#content + 1] = label(short('Requires: ' .. table.concat(row.dependencies, ', '), 65), 0.25)
    end
    content[#content + 1] = {n = G.UIT.R, config = {align = 'cm', padding = 0.1}, nodes = {
        button('Repository', row.repo and 'ln_mod_repository' or nil, row, 2.7),
        button(row.queued and 'Undo change' or row.action, (row.queued or not row.locked) and 'ln_mod_queue' or nil,
            row, 2.7, G.C.BLUE),
    }}
    return create_UIBox_generic_options({contents = content, minw = 8, back_func = 'ln_mod_return'})
end

return M
