-- Lua-natic's small, platform-neutral settings panel.
local M = {}

function M.install(version, runtime)
    if M.installed then return end
    M.installed = true
    local path = 'portable_loader/settings.cfg'
    local saved = love.filesystem.read(path)
    local preferences = {hide_title_cards = saved and saved:match('hide_title_cards=true') ~= nil or false}
    local hidden = setmetatable({}, {__mode = 'k'})
    local status = {text = ''}
    local platform = love.system.getOS()
    platform = ({['OS X'] = 'macOS', ['Nintendo Switch'] = 'Switch'})[platform] or platform

    local function sync_card(card)
        if not card.states then return end
        if preferences.hide_title_cards and G.title_top and card.area == G.title_top then
            if not hidden[card] then hidden[card] = {visible = card.states.visible} end
            card.states.visible = false
        elseif hidden[card] then
            card.states.visible = hidden[card].visible
            hidden[card] = nil
        end
    end
    local function sync_title()
        for card in pairs(hidden) do sync_card(card) end
        if G.title_top then
            for _, card in ipairs(G.title_top.cards or {}) do sync_card(card) end
        end
    end
    local function save()
        sync_title()
        local ok, err = love.filesystem.createDirectory('portable_loader')
        if ok then
            ok, err = love.filesystem.write(path,
                'hide_title_cards=' .. tostring(preferences.hide_title_cards) .. '\n')
        end
        status.text = ok and '' or 'Could not save this setting'
        if not ok and runtime then runtime.log('Settings save failed: ' .. tostring(err)) end
    end

    -- Apply to title-area cards only, including ones subsequently added by mods.
    local update = Card.update
    Card.update = function(self, ...)
        update(self, ...)
        sync_card(self)
    end
    local draw = Card.draw
    Card.draw = function(self, ...)
        if preferences.hide_title_cards and G.title_top and self.area == G.title_top then return end
        return draw(self, ...)
    end

    local function logo()
        local atlas = G.ASSET_ATLAS.lua_natic_logo
        if not atlas then
            local image = love.graphics.newImage('portable_loader/branding/logo.png')
            image:setFilter('linear', 'linear')
            local width, height = image:getDimensions()
            atlas = {name = 'lua_natic_logo', image = image, px = width, py = height}
            G.ASSET_ATLAS.lua_natic_logo = atlas
        end
        local sprite = Sprite(0, 0, 3.8, 3.8 * atlas.py / atlas.px, atlas, {x = 0, y = 0})
        sprite.states.drag.can = false
        sprite.states.hover.can = false
        sprite.states.collide.can = false
        return sprite
    end
    local function text_row(text, scale, colour)
        return {n = G.UIT.R, config = {align = 'cm', padding = 0.08}, nodes = {
            {n = G.UIT.T, config = {text = text, scale = scale, colour = colour or G.C.WHITE, shadow = true}}
        }}
    end
    G.FUNCS.lua_natic_settings = function()
        status.text = ''
        G.SETTINGS.paused = true
        G.FUNCS.overlay_menu({definition = create_UIBox_generic_options({
            back_func = 'options',
            contents = {
                {n = G.UIT.R, config = {align = 'cm', padding = 0.08, minw = 6.5}, nodes = {
                    {n = G.UIT.O, config = {object = logo()}}
                }},
                text_row('Version ' .. version .. ' - ' .. platform, 0.4),
                {n = G.UIT.R, config = {align = 'cm', minh = 0.2}, nodes = {}},
                create_toggle({label = 'Hide title cards', ref_table = preferences,
                    ref_value = 'hide_title_cards', callback = save}),
                {n = G.UIT.R, config = {align = 'cm', padding = 0.04}, nodes = {
                    {n = G.UIT.T, config = {ref_table = status, ref_value = 'text', scale = 0.3, colour = G.C.RED}}
                }},
                {n = G.UIT.R, config = {align = 'cm', minh = 0.15}, nodes = {}},
                text_row('Created by WateryContinent', 0.32),
                text_row('(yes i know cool text to the rescue)', 0.25, {1, 1, 1, 0.45})
            }
        })})
    end

    -- Keep the existing prominent Options button, but open the simpler panel.
    local function has_label(node)
        if type(node) ~= 'table' then return false end
        if node.config and node.config.text == 'Lua-natic' then return true end
        for _, child in pairs(node.nodes or {}) do
            if has_label(child) then return true end
        end
        return false
    end
    local function route_button(node)
        if type(node) ~= 'table' then return end
        if node.config and node.config.button and has_label(node) then
            node.config.button = 'lua_natic_settings'
        end
        for _, child in pairs(node.nodes or {}) do route_button(child) end
    end
    local options = create_UIBox_options
    create_UIBox_options = function(...)
        local definition = options(...)
        route_button(definition)
        return definition
    end
end

return M
