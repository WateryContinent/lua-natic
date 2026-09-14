-- Compact only JokerDisplay's information tab, not its Config page.
local M = {}

function M.install()
    if M.installed or not JokerDisplay then return end
    local platform = love.system.getOS()
    if platform ~= 'iOS' and platform ~= 'Android' then return end
    M.installed = true

    local mod = SMODS and SMODS.Mods and SMODS.Mods.JokerDisplay
    if mod and mod.description_loc_vars then
        local description = mod.description_loc_vars
        mod.description_loc_vars = function(...)
            local original = description(...) or {}
            local result = {}
            for key, value in pairs(original) do result[key] = value end
            result.scale = math.min(result.scale or 1, 0.85)
            return result
        end
    end

    local custom_menu = JokerDisplay.custom_menu_ui
    if not custom_menu then return end
    local function compact(node)
        if type(node) ~= 'table' then return end
        local config = node.config
        if config then
            if type(config.padding) == 'number' and config.padding > 0.04 then
                config.padding = 0.04
            end
            if config.button then
                config.minh = math.min(config.minh or 0.55, 0.55)
                config.minw = math.min(config.minw or 2, 2)
            end
            if node.n == G.UIT.T and type(config.scale) == 'number' then
                config.scale = math.min(config.scale, 0.32)
            end
        end
        for _, child in pairs(node.nodes or {}) do compact(child) end
    end
    JokerDisplay.custom_menu_ui = function(nodes, ...)
        local count = #nodes
        local result = custom_menu(nodes, ...)
        -- Only touch the links added by JokerDisplay, not Steamodded's
        -- surrounding tabs, another mod's menu, or any settings controls.
        for index = count + 1, #nodes do compact(nodes[index]) end
        return result
    end
end

return M
