local M = {}
local store = require('portable_loader.user_data')
local json = require('portable_loader.mod_json')
local actions, order = {}, {}
local config, installed, hooked, editing, capture, load_error
local page, selected, status, suppress_mouse_until = 1, 1, '', 0
local filename = 'mobile-shortcuts.json'

local function copy(value) return json.decode(json.encode(value)) end
local function clamp(value, low, high) return math.max(low, math.min(high, value)) end
local function now() return love.timer and love.timer.getTime() or os.clock() end

function M.register_action(id, action)
    assert(type(id) == 'string' and id:match('^[%w_.%-]+$'), 'Invalid shortcut ID')
    assert(not actions[id], 'Shortcut already registered: ' .. id)
    assert(type(action) == 'table' and type(action.label) == 'string'
        and type(action.available) == 'function' and type(action.run) == 'function', 'Invalid shortcut action')
    actions[id] = action
    order[#order + 1] = id
end

local function controller_free()
    local controller = G and G.CONTROLLER
    if not controller then return false end
    if controller.dragging and controller.dragging.target then return false end
    if controller.locked == true then return false end
    for _, locked in pairs(controller.locks or {}) do if locked then return false end end
    return true
end

local function hand_ready()
    return G and G.STATES and G.STATE == G.STATES.SELECTING_HAND and G.hand and controller_free()
end

local function find_button(callback)
    local visited = {}
    local function find(node, depth)
        if type(node) ~= 'table' or visited[node] or depth > 20 then return end
        visited[node] = true
        if node.states and node.states.visible == false then return end
        if node.config and node.config.button == callback and type(node.click) == 'function' then return node end
        for _, child in pairs(node.children or {}) do
            local found = find(child, depth + 1)
            if found then return found end
        end
        if node.config and type(node.config.object) == 'table' then return find(node.config.object, depth + 1) end
    end
    for _, key in ipairs({'buttons', 'shop', 'HUD'}) do
        local found = find(G and G[key], 0)
        if found then return found end
    end
end

M.register_action('deselect', {label = 'Deselect hand', available = function()
    return hand_ready() and #(G.hand.highlighted or {}) > 0
end, run = function() G.hand:unhighlight_all() end})
M.register_action('sort_rank', {label = 'Sort by rank', available = hand_ready,
    run = function() G.hand:sort('value') end})
M.register_action('sort_suit', {label = 'Sort by suit', available = hand_ready,
    run = function() G.hand:sort('suit') end})
for _, definition in ipairs({
    {'play', 'Play hand', 'play_cards_from_highlighted'},
    {'discard', 'Discard', 'discard_cards_from_highlighted'},
    {'reroll', 'Reroll shop', 'reroll_shop'},
}) do
    local callback = definition[3]
    M.register_action(definition[1], {label = definition[2], available = function()
        return controller_free() and find_button(callback) ~= nil
    end, run = function()
        local widget = find_button(callback)
        if widget and controller_free() then widget:click() end
    end})
end

local function load_config()
    if config then return end
    local ok, value = pcall(function()
        local saved = store.read_json(filename)
        if not saved then
            return {format = 1, enabled = false, buttons = {
                {action = 'deselect', x = 0.64, y = 0.9, size = 1},
                {action = 'sort_rank', x = 0.8, y = 0.9, size = 1},
            }}
        end
        assert(saved.format == 1 and type(saved.enabled) == 'boolean' and type(saved.buttons) == 'table', 'Invalid shortcut settings')
        assert(#saved.buttons <= 6, 'Too many shortcut buttons')
        for _, button in ipairs(saved.buttons) do
            assert(type(button.action) == 'string', 'Invalid shortcut action')
            for _, key in ipairs({'x', 'y', 'size'}) do
                local number = button[key]
                assert(type(number) == 'number' and number == number and math.abs(number) < math.huge, 'Invalid shortcut position')
            end
            button.x, button.y = clamp(button.x, 0, 1), clamp(button.y, 0, 1)
            button.size = clamp(button.size, 0.65, 1.5)
        end
        return saved
    end)
    if ok then config = value else load_error = tostring(value) end
end

local function change(callback)
    assert(config and not load_error, load_error or 'Shortcut settings unavailable')
    local candidate = copy(config)
    callback(candidate)
    store.write_json(filename, candidate)
    config = candidate
end

local function mobile()
    local os_name = love.system.getOS()
    return os_name == 'iOS' or os_name == 'Android'
end

local function visible()
    return editing or (config and config.enabled and mobile() and G and G.STAGES
        and G.STAGE == G.STAGES.RUN and not G.SETTINGS.paused and not G.OVERLAY_MENU)
end

local function safe_area()
    local w, h = love.graphics.getDimensions()
    local x, y = 0, 0
    if love.window.getSafeArea then
        local ok, sx, sy, sw, sh = pcall(love.window.getSafeArea)
        if ok and sw and sh and sw > 0 and sh > 0 then x, y, w, h = sx, sy, sw, sh end
    end
    local scale = math.max(0.5, math.min(w / 960, h / 540))
    local padding = 8 * scale
    return x + padding, y + padding, w - 2 * padding, h - 2 * padding, scale
end

local function rectangle(button)
    local x, y, w, h, scale = safe_area()
    local bw, bh = math.min(w, 128 * scale * button.size), math.min(h, 44 * scale * button.size)
    local cx = clamp(x + button.x * w, x + bw / 2, x + w - bw / 2)
    local cy = clamp(y + button.y * h, y + bh / 2, y + h - bh / 2)
    return {x = cx - bw / 2, y = cy - bh / 2, w = bw, h = bh}
end

local function inside(rect, x, y)
    return x >= rect.x and x <= rect.x + rect.w and y >= rect.y and y <= rect.y + rect.h
end

local function available(button)
    local action = actions[button.action]
    if not action then return false end
    local ok, value = pcall(action.available)
    return ok and not not value
end

local function cancel_game_touch()
    local input = package.loaded['portable_loader.touch_input']
    if input and input.cancel then input.cancel() end
end

local function toolbar()
    local x, y, w, _, scale = safe_area()
    local bw, bh, gap = 90 * scale, 40 * scale, 8 * scale
    return {
        {id = 'cancel', label = 'Cancel', x = x + w - bw, y = y, w = bw, h = bh},
        {id = 'save', label = 'Save', x = x + w - bw * 2 - gap, y = y, w = bw, h = bh},
        {id = 'larger', label = 'Size +', x = x, y = y + bh + gap, w = bw, h = bh},
        {id = 'smaller', label = 'Size -', x = x + bw + gap, y = y + bh + gap, w = bw, h = bh},
    }
end

local function hit(x, y)
    if editing then
        for _, rect in ipairs(toolbar()) do if inside(rect, x, y) then return rect.id, rect end end
    end
    local buttons = (editing or config).buttons
    for index = #buttons, 1, -1 do
        local rect = rectangle(buttons[index])
        if inside(rect, x, y) then return index, rect end
    end
end

local function finish_edit(save)
    if save then
        local ok, err = pcall(store.write_json, filename, editing)
        if not ok then status = tostring(err); return end
        config = editing
    end
    editing, capture = nil, nil
    cancel_game_touch()
    G.FUNCS.lua_natic_shortcuts()
end

local function activate(target)
    if editing then
        if target == 'save' then finish_edit(true)
        elseif target == 'cancel' then finish_edit(false)
        elseif target == 'larger' or target == 'smaller' then
            local button = editing.buttons[selected]
            if button then button.size = clamp(button.size + (target == 'larger' and 0.1 or -0.1), 0.65, 1.5) end
        end
        return
    end
    local button = config.buttons[target]
    if button and visible() and available(button) then
        local ok, err = pcall(actions[button.action].run)
        if not ok then
            status = tostring(err)
            M.notice_until = now() + 5
            print('[Lua-natic shortcuts] ' .. status)
        end
    end
end

local function intercept(name, a, b, c, d, e)
    if (name == 'focus' or name == 'visible') and not a then
        capture = nil
        cancel_game_touch()
        return false
    end
    if name == 'resize' then capture = nil; cancel_game_touch(); return false end
    if editing and name == 'keypressed' and a == 'escape' then finish_edit(false); return true end
    local touch = name == 'touchpressed' or name == 'touchmoved' or name == 'touchreleased'
    local mouse = name == 'mousepressed' or name == 'mousemoved' or name == 'mousereleased'
    if not touch and not mouse then return false end
    local synthetic = mouse and ((name == 'mousemoved' and e) or (name ~= 'mousemoved' and d))
    -- SDL may send the synthetic mouse press before touchpressed. Never let
    -- that duplicate own the gesture: its release must not strand a capture.
    -- Do not cancel the native touch queue here; it may belong to a game card.
    if synthetic and (visible() or capture or now() < suppress_mouse_until) then return true end
    if not visible() then capture = nil; return false end
    local pointer, x, y = touch and a or 'mouse', touch and b or a, touch and c or b
    local pressed = name == 'touchpressed' or name == 'mousepressed'
    local released = name == 'touchreleased' or name == 'mousereleased'
    if pressed and (touch or c == 1) and not capture then
        if not editing and (not controller_free() or (touch and #love.touch.getTouches() > 1)) then return false end
        local target, rect = hit(x, y)
        if target then
            capture = {pointer = pointer, target = target, dx = x - rect.x, dy = y - rect.y}
            if editing and type(target) == 'number' then selected = target end
            suppress_mouse_until = now() + 0.4
            cancel_game_touch()
            return true
        end
    end
    if capture and pointer == capture.pointer then
        local target = capture.target
        if editing and type(target) == 'number' then
            local button = editing.buttons[target]
            local rect = rectangle(button)
            local sx, sy, w, h = safe_area()
            button.x = clamp((x - capture.dx + rect.w / 2 - sx) / w, rect.w / (2 * w), 1 - rect.w / (2 * w))
            button.y = clamp((y - capture.dy + rect.h / 2 - sy) / h, rect.h / (2 * h), 1 - rect.h / (2 * h))
        end
        cancel_game_touch()
        suppress_mouse_until = now() + 0.4
        if released then
            capture = nil
            if hit(x, y) == target then activate(target) end
        end
        return true
    end
    if editing then cancel_game_touch(); return true end
    return false
end

local function release_stale_capture()
    if not capture then return end
    local down = false
    if capture.pointer == 'mouse' then
        down = love.mouse.isDown(1)
    else
        for _, id in ipairs(love.touch.getTouches()) do
            if id == capture.pointer then down = true; break end
        end
    end
    -- A cancelled touch can disappear without a release event (for example
    -- during an iOS system gesture). Clear ownership without activating it.
    if not down then
        capture = nil
        cancel_game_touch()
    end
end

local function pixel_box(rect, colour, down)
    local graphics = love.graphics
    local corner = math.max(2, math.floor(rect.h * 0.1))
    local function shape(y)
        graphics.rectangle('fill', rect.x + corner, y, rect.w - 2 * corner, rect.h)
        graphics.rectangle('fill', rect.x, y + corner, rect.w, rect.h - 2 * corner)
    end
    graphics.setColor(0.07, 0.12, 0.13, 0.9); shape(rect.y + 4)
    graphics.setColor(colour); shape(rect.y + (down and 3 or 0))
end

local function label(text, rect)
    local graphics, font = love.graphics, love.graphics.getFont()
    local scale = math.min((rect.w - 14) / math.max(1, font:getWidth(text)), (rect.h - 12) / font:getHeight())
    local x, y = rect.x + (rect.w - font:getWidth(text) * scale) / 2, rect.y + (rect.h - font:getHeight() * scale) / 2
    graphics.setColor(0.08, 0.12, 0.13, 0.7); graphics.print(text, x + 1, y + 2, 0, scale, scale)
    graphics.setColor(1, 1, 1, 1); graphics.print(text, x, y, 0, scale, scale)
end

local function draw()
    if not visible() then return end
    local graphics = love.graphics
    graphics.push('all')
    graphics.origin(); graphics.setShader(); graphics.setScissor(); graphics.setBlendMode('alpha')
    if G.LANG and G.LANG.font and G.LANG.font.FONT then graphics.setFont(G.LANG.font.FONT) end
    if editing then
        local w, h = graphics.getDimensions()
        graphics.setColor(0.05, 0.09, 0.1, 0.45); graphics.rectangle('fill', 0, 0, w, h)
    end
    local buttons = (editing or config).buttons
    local mx, my = love.mouse.getPosition()
    for index, button in ipairs(buttons) do
        local rect, action = rectangle(button), actions[button.action]
        local enabled = editing or available(button)
        local colour = enabled and {0.0, 0.57, 0.78, 0.94} or {0.25, 0.3, 0.31, 0.75}
        if editing and index == selected or (enabled and inside(rect, mx, my) and not mobile()) then colour = {0.94, 0.58, 0.05, 1} end
        pixel_box(rect, colour, capture and capture.target == index)
        label(action and action.label or 'Unavailable mod action', rect)
    end
    if editing then
        local x, y, w, _, scale = safe_area()
        label('Drag shortcuts to move them', {x = x, y = y, w = math.max(100, w - 205 * scale), h = 40 * scale})
        for _, rect in ipairs(toolbar()) do
            pixel_box(rect, rect.id == 'save' and {0.2, 0.6, 0.43, 1} or {0.25, 0.34, 0.36, 1}, capture and capture.target == rect.id)
            label(rect.label, rect)
        end
        if status ~= '' then label(status:sub(1, 80), {x = x, y = y + 92 * scale, w = w, h = 26 * scale}) end
    elseif M.notice_until and now() < M.notice_until then
        local x, y, w, _, scale = safe_area()
        label(status:sub(1, 80), {x = x, y = y, w = w, h = 30 * scale})
    end
    graphics.pop()
end

local function hook()
    if hooked then return end
    hooked = true
    local previous_draw, previous_poll = love.draw, love.event.poll
    love.draw = function(...)
        if previous_draw then previous_draw(...) end
        draw()
    end
    love.event.poll = function()
        local iterator, state, initial = previous_poll()
        return function(s, cursor)
            while true do
                local event = {iterator(s, cursor)}
                if not event[1] then return end
                cursor = event[1]
                if not intercept(unpack(event)) then return unpack(event) end
            end
        end, state, initial
    end
end

local function text_row(text, scale)
    return {n = G.UIT.R, config = {align = 'cm', padding = 0.06}, nodes = {
        {n = G.UIT.T, config = {text = text, scale = scale or 0.32, colour = G.C.UI.TEXT_LIGHT}},
    }}
end

local function button(label_text, callback, colour)
    return {n = G.UIT.R, config = {align = 'cm', padding = 0.06}, nodes = {
        UIBox_button({label = {label_text}, button = callback, minw = 5.6, minh = 0.5,
            scale = 0.33, colour = colour or G.C.BLUE}),
    }}
end

local function screen(rows, back)
    if status ~= '' then rows[#rows + 1] = text_row(status:sub(1, 80), 0.25) end
    local previous = G.OVERLAY_MENU
    local refresh = previous and previous.lua_natic_shortcuts
    local jiggle = G.ROOM and G.ROOM.jiggle
    G.SETTINGS.paused = true
    G.FUNCS.overlay_menu({
        definition = create_UIBox_generic_options({
            back_func = back or 'lua_natic_shortcuts', contents = rows,
        }),
        config = refresh and {align = 'cm', offset = {x = 0, y = 0}, major = G.ROOM_ATTACH, bond = 'Weak'} or nil,
    })
    G.OVERLAY_MENU.lua_natic_shortcuts = true
    if refresh then
        G.OVERLAY_MENU:align_to_major()
        G.OVERLAY_MENU:hard_set_VT()
        if G.ROOM then G.ROOM.jiggle = jiggle end
    end
end

local function mutate(callback, next_screen)
    local ok, err = pcall(change, callback)
    status = ok and '' or tostring(err):gsub('^.-:%d+: ', '')
    next_screen()
end

function M.install()
    if installed then return end
    installed = true
    load_config()
    G.FUNCS.lua_natic_shortcuts = function()
        local rows = {text_row('Mobile shortcuts', 0.55)}
        if load_error then
            rows[#rows + 1] = text_row('Could not read your saved layout. It has not been changed.', 0.26)
            status = load_error
        else
            rows[#rows + 1] = button('Shortcuts: ' .. (config.enabled and 'On' or 'Off'), 'ln_shortcuts_toggle', config.enabled and G.C.GREEN or G.C.GREY)
            rows[#rows + 1] = button('Move / resize buttons', 'ln_shortcuts_layout', G.C.ORANGE)
            rows[#rows + 1] = button('Add button', 'ln_shortcuts_add', G.C.GREEN)
            page = clamp(page, 1, math.max(1, math.ceil(#config.buttons / 3)))
            for index = (page - 1) * 3 + 1, math.min(page * 3, #config.buttons) do
                local slot = index
                local action = actions[config.buttons[index].action]
                local callback = 'ln_shortcuts_slot_' .. index
                G.FUNCS[callback] = function() selected, status = slot, ''; G.FUNCS.ln_shortcuts_details() end
                rows[#rows + 1] = button(index .. '. ' .. (action and action.label or 'Unavailable action'), callback)
            end
            if #config.buttons > 3 then rows[#rows + 1] = button('Page ' .. page .. ' / 2  >', 'ln_shortcuts_page') end
            rows[#rows + 1] = text_row('Shown during play on mobile. Up to six buttons.', 0.27)
        end
        screen(rows, 'lua_natic_preferences')
    end
    G.FUNCS.ln_shortcuts_toggle = function()
        mutate(function(value) value.enabled = not value.enabled end, G.FUNCS.lua_natic_shortcuts)
    end
    G.FUNCS.ln_shortcuts_add = function()
        mutate(function(value)
            assert(#value.buttons < 6, 'You can place up to six buttons')
            local used = {}; for _, item in ipairs(value.buttons) do used[item.action] = true end
            local id = order[1]; for _, candidate in ipairs(order) do if not used[candidate] then id = candidate; break end end
            value.buttons[#value.buttons + 1] = {action = id, x = 0.5, y = 0.65, size = 1}
            selected = #value.buttons
        end, G.FUNCS.lua_natic_shortcuts)
    end
    G.FUNCS.ln_shortcuts_page = function() page = page == 1 and 2 or 1; G.FUNCS.lua_natic_shortcuts() end
    G.FUNCS.ln_shortcuts_details = function()
        local item = config.buttons[selected]
        if not item then return G.FUNCS.lua_natic_shortcuts() end
        local action = actions[item.action]
        screen({text_row('Button ' .. selected, 0.5),
            button('Action: ' .. (action and action.label or 'Unavailable') .. '  >', 'ln_shortcuts_action'),
            text_row('Size: ' .. math.floor(item.size * 100 + 0.5) .. '%', 0.32),
            button('Smaller', 'ln_shortcuts_smaller'), button('Larger', 'ln_shortcuts_larger'),
            button('Move on screen', 'ln_shortcuts_layout', G.C.ORANGE),
            button('Remove button', 'ln_shortcuts_remove', G.C.RED)})
    end
    G.FUNCS.ln_shortcuts_action = function()
        mutate(function(value)
            local index = 0
            for i, id in ipairs(order) do if id == value.buttons[selected].action then index = i; break end end
            value.buttons[selected].action = order[index % #order + 1]
        end, G.FUNCS.ln_shortcuts_details)
    end
    G.FUNCS.ln_shortcuts_smaller = function()
        mutate(function(value) value.buttons[selected].size = clamp(value.buttons[selected].size - 0.1, 0.65, 1.5) end, G.FUNCS.ln_shortcuts_details)
    end
    G.FUNCS.ln_shortcuts_larger = function()
        mutate(function(value) value.buttons[selected].size = clamp(value.buttons[selected].size + 0.1, 0.65, 1.5) end, G.FUNCS.ln_shortcuts_details)
    end
    G.FUNCS.ln_shortcuts_remove = function()
        mutate(function(value) table.remove(value.buttons, selected) end, G.FUNCS.lua_natic_shortcuts)
    end
    G.FUNCS.ln_shortcuts_layout = function()
        editing, status, capture = copy(config), '', nil
        selected = clamp(selected, 1, math.max(1, #editing.buttons))
        cancel_game_touch()
        if G.OVERLAY_MENU then G.OVERLAY_MENU:remove(); G.OVERLAY_MENU = nil end
        G.SETTINGS.paused = true
    end
    local update = love.update
    love.update = function(...)
        hook()
        release_stale_capture()
        if update then return update(...) end
    end
end

return M
