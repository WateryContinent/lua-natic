-- Fit menu contents, not their deliberately oversized dimming backdrops.
local M = {}

function M.install()
    if M.installed then return end
    M.installed = true

    local function bounds()
        local room = G.ROOM_ATTACH and G.ROOM_ATTACH.T
        if not room or room.w <= 0 or room.h <= 0 then return end
        local left, top, right, bottom = 0, 0, 0, 0
        if love.window and love.window.getSafeArea then
            local ok, x, y, w, h = pcall(love.window.getSafeArea)
            local width, height = love.graphics.getDimensions()
            if ok and x and y and w and h and width > 0 and height > 0 then
                left, top = math.max(0, x / width), math.max(0, y / height)
                right, bottom = math.max(0, (width - x - w) / width), math.max(0, (height - y - h) / height)
            end
        end
        local margin = 0.2
        return {x = room.x + left * room.w + margin, y = room.y + top * room.h + margin,
            w = room.w * (1 - left - right) - 2 * margin,
            h = room.h * (1 - top - bottom) - 2 * margin}
    end

    local generic = create_UIBox_generic_options
    create_UIBox_generic_options = function(...)
        local definition = generic(...)
        local panel = definition.nodes and definition.nodes[1]
        if panel and panel.config then panel.config.lua_natic_fit = true end
        return definition
    end
    local speech = G.UIDEF.speech_bubble
    G.UIDEF.speech_bubble = function(...)
        local definition = speech(...)
        definition.config.lua_natic_fit = true
        return definition
    end
    local character_button = create_UIBox_character_button
    create_UIBox_character_button = function(...)
        local definition = character_button(...)
        definition.config.lua_natic_fit = true
        return definition
    end

    local function button_count(node)
        if type(node) ~= 'table' then return 0 end
        local count = node.config and node.config.button and 1 or 0
        for _, child in pairs(node.nodes or {}) do count = count + button_count(child) end
        return count
    end
    local function grid_options(node)
        if type(node) ~= 'table' or not node.nodes then return end
        local rows, simple = {}, true
        for _, child in ipairs(node.nodes) do
            rows[#rows + 1] = child
            if button_count(child) ~= 1 then simple = false end
        end
        if simple and #rows >= 8 then
            local grid = {}
            for index = 1, #rows, 2 do
                local columns = {{n = G.UIT.C, config = {align = 'cm'}, nodes = {rows[index]}}}
                if rows[index + 1] then
                    columns[#columns + 1] = {n = G.UIT.C, config = {align = 'cm'}, nodes = {rows[index + 1]}}
                end
                grid[#grid + 1] = {n = G.UIT.R, config = {align = 'cm', padding = 0.08}, nodes = columns}
            end
            node.nodes = grid
            return
        end
        for _, child in pairs(node.nodes) do grid_options(child) end
    end
    local options = create_UIBox_options
    create_UIBox_options = function(...)
        local definition = options(...)
        grid_options(definition)
        return definition
    end

    local function find_panel(node)
        if node.config and node.config.lua_natic_fit then return node end
        for _, child in pairs(node.children or {}) do
            local panel = find_panel(child)
            if panel then return panel end
        end
    end
    local dimensions = {'w', 'h', 'minw', 'minh', 'min_h', 'maxw', 'maxh', 'padding', 'r', 'emboss', 'scale'}
    local function remember(node, entries, seen)
        local config = node.config
        if config and not seen[config] then
            seen[config] = true
            local values = {}
            for _, key in ipairs(dimensions) do
                if type(config[key]) == 'number' then values[key] = config[key] end
            end
            if node.UIT == G.UIT.R or node.UIT == G.UIT.C or node.UIT == G.UIT.ROOT then
                values.padding = values.padding or G.UIT.padding
            end
            local object = config.object
            if object and object.T then
                values.w, values.h = values.w or object.T.w, values.h or object.T.h
            end
            entries[#entries + 1] = {config = config, values = values, object = object,
                text_scale = object and object.strings and object.config and object.config.scale}
        end
        for _, child in pairs(node.children or {}) do remember(child, entries, seen) end
    end
    local function fit(box)
        local state = box.lua_natic_fit_state
        if not state or box.REMOVED or box.lua_natic_fitting then return end
        local area = bounds()
        if not area or area.w <= 0 or area.h <= 0 then return end
        box.lua_natic_fitting = true
        if state.width ~= area.w or state.height ~= area.h then
            local factor = math.min(1, area.w / state.natural_w, area.h / state.natural_h)
            if factor < 1 then factor = factor * 0.96 end
            for _, entry in ipairs(state.entries) do
                for key, value in pairs(entry.values) do entry.config[key] = value * factor end
                if entry.text_scale and entry.object.update_text then
                    entry.object.config.scale = entry.text_scale * factor
                    entry.object:update_text(true)
                end
            end
            box:recalculate()
            state.width, state.height = area.w, area.h
        end
        local panel = state.panel.T
        local x = math.max(area.x, math.min(panel.x, area.x + area.w - panel.w))
        local y = math.max(area.y, math.min(panel.y, area.y + area.h - panel.h))
        local dx, dy = x - panel.x, y - panel.y
        if math.abs(dx) > 0.001 or math.abs(dy) > 0.001 then
            local old = box.alignment.offset
            local offset = {x = old.x + dx, y = old.y + dy}
            box.config.offset = offset
            box:set_alignment({offset = offset})
            box:align_to_major()
            box.VT.x, box.VT.y = box.T.x, box.T.y
            box.UIRoot:initialize_VT()
        end
        box.lua_natic_fitting = nil
    end
    local init = UIBox.init
    UIBox.init = function(self, args, ...)
        local result = init(self, args, ...)
        local panel = find_panel(self.UIRoot)
        if panel then
            local entries = {}
            remember(panel, entries, {})
            self.lua_natic_fit_state = {panel = panel, entries = entries,
                natural_w = math.max(panel.T.w, 0.001), natural_h = math.max(panel.T.h, 0.001)}
            fit(self)
        end
        return result
    end
    local move = UIBox.move
    UIBox.move = function(self, ...)
        local result = move(self, ...)
        fit(self)
        return result
    end
end

return M
