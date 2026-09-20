-- Lua-natic's small, platform-neutral settings panel.
local M = {}

function M.install(version, runtime)
    if M.installed then return end
    M.installed = true
    local path = 'portable_loader/settings.cfg'
    local saved = love.filesystem.read(path)
    -- The new opt-in starts disabled, including when upgrading the old setting.
    local preferences = {enable_menu_cards = saved and saved:match('enable_menu_cards=true') ~= nil or false}
    preferences.enable_title_logo = not (saved and saved:match('enable_title_logo=false'))
    preferences.use_smods_mod_view = saved and saved:match('use_smods_mod_view=true') ~= nil or false
    local music = require('portable_loader.music')
    local main_menu = require('portable_loader.main_menu')
    local valid_music = {}
    for _, option in ipairs(music.options) do valid_music[option.id] = true end
    for _, area in ipairs(music.contexts) do
        local key = 'music_' .. area.key
        local value = ('\n' .. (saved or '') .. '\n'):match('\n' .. key .. '=([%w_]+)\n')
        preferences[key] = valid_music[value] and value or area.default
    end
    local function title_card(card)
        if not card then return false end
        if G.title_top and card.area == G.title_top then
            card.lua_natic_title_card = true
        end
        return card.lua_natic_title_card == true
    end
    local function quiet_title_feedback(card, message)
        return title_card(card) and (not preferences.enable_menu_cards
            or message == localize('k_nope_ex'))
    end
    -- Menu cards may materialize before CardArea.emplace assigns their area.
    -- Silence their transitions without muting cards in a run or collection.
    for _,name in ipairs({'start_dissolve','start_materialize'}) do
        local original = Card[name]
        Card[name] = function(card, colours, silent, ...)
            local menu = G.STAGES and G.STAGE == G.STAGES.MAIN_MENU and not G.OVERLAY_MENU
            local decorative = title_card(card) or (menu and G.title_top and not card.area)
            return original(card, colours, silent or decorative, ...)
        end
    end
    -- Install after startup so mod-provided sound and feedback hooks are retained.
    local load = love.load
    love.load = function(...)
        local result = load(...)
        -- The menu intro also plays these directly in delayed events, outside
        -- start_materialize/start_dissolve. Keep music and ordinary UI sounds.
        local sound = play_sound
        play_sound = function(code, ...)
            if G.STAGES and G.STAGE == G.STAGES.MAIN_MENU and not G.OVERLAY_MENU
                and type(code) == 'string' and (code == 'whoosh1' or code == 'whoosh2'
                    or code:match('^crumple%d+$') or code:match('^magic_crumple%d+$')) then
                return
            end
            return sound(code, ...)
        end
        -- Mods can replace Card.draw during startup rather than wrap it.
        -- Install the visibility gate around the final modded draw methods.
        local draw = Card.draw
        Card.draw = function(card, ...)
            if not preferences.enable_menu_cards and title_card(card) then return end
            return draw(card, ...)
        end
        local draw_area = CardArea.draw
        CardArea.draw = function(area, ...)
            if not preferences.enable_menu_cards and G.title_top and area == G.title_top then
                return
            end
            return draw_area(area, ...)
        end
        music.install(preferences, runtime)
        require('portable_loader.backgrounds').install(runtime)
        require('portable_loader.mod_manager').install(runtime, preferences)
        main_menu.install()
        require('portable_loader.save_backups').install()
        require('portable_loader.mod_profiles').install()
        require('portable_loader.shortcuts').install()
        -- Block hidden title-card input without overwriting live state flags.
        -- Startup animations also change those flags; snapshots went stale.
        for _,name in ipairs({'collides_with_point','can_drag','hover'}) do
            local original = Card[name]
            if original then
                Card[name] = function(card, ...)
                    if not preferences.enable_menu_cards and title_card(card) then return false end
                    return original(card, ...)
                end
            end
        end
        local attention = attention_text
        attention_text = function(args, ...)
            if args and quiet_title_feedback(args.major, args.text) then return end
            return attention(args, ...)
        end
        local status_text = card_eval_status_text
        card_eval_status_text = function(card, kind, amount, percent, direction, extra, ...)
            if quiet_title_feedback(card, extra and extra.message) then return end
            return status_text(card, kind, amount, percent, direction, extra, ...)
        end
        local click = Card.click
        Card.click = function(card, ...)
            if not preferences.enable_menu_cards and title_card(card) then return end
            return click(card, ...)
        end
        return result
    end
    local status = {text = ''}
    local platform = love.system.getOS()
    platform = ({['OS X'] = 'macOS', ['Nintendo Switch'] = 'Switch'})[platform] or platform

    local function sync_title()
        if G.title_top and not preferences.enable_menu_cards then
            for _,card in ipairs(G.title_top.cards or {}) do
                title_card(card)
                card:stop_hover()
                if G.CONTROLLER.dragging.target == card then
                    G.CONTROLLER.dragging.target = nil
                    card.states.drag.is = false
                end
            end
        end
    end
    local function save()
        sync_title()
        local branding = package.loaded['portable_loader.branding']
        if branding and branding.set_title_logo then branding.set_title_logo(preferences.enable_title_logo) end
        local ok, err = love.filesystem.createDirectory('portable_loader')
        if ok then
            local lines = {'enable_menu_cards=' .. tostring(preferences.enable_menu_cards),
                'enable_title_logo=' .. tostring(preferences.enable_title_logo),
                'use_smods_mod_view=' .. tostring(preferences.use_smods_mod_view)}
            for _, area in ipairs(music.contexts) do
                local key = 'music_' .. area.key
                lines[#lines + 1] = key .. '=' .. preferences[key]
            end
            ok, err = love.filesystem.write(path, table.concat(lines, '\n') .. '\n')
        end
        status.text = ok and '' or 'Could not save this setting'
        if not ok and runtime then runtime.log('Settings save failed: ' .. tostring(err)) end
    end

    -- Apply to title-area cards only, including ones subsequently added by mods.
    local update = Card.update
    Card.update = function(self, ...)
        title_card(self)
        update(self, ...)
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
    G.FUNCS.lua_natic_music_choice = function(args)
        local key = args.cycle_config.ref_value
        local option = music.options[args.to_key]
        if option and preferences[key] ~= nil then
            preferences[key] = option.id
            save()
        end
    end
    G.FUNCS.lua_natic_music_settings = function()
        status.text = ''
        local labels = {}
        for _, option in ipairs(music.options) do labels[#labels + 1] = option.label end
        local contents = {
            {n = G.UIT.R, config = {align = 'cm', minw = 7.4, padding = 0.08}, nodes = {
                {n = G.UIT.T, config = {text = 'Music themes', scale = 0.5, colour = G.C.WHITE, shadow = true}}
            }},
            text_row('Choose the soundtrack for each part of the game.', 0.27, {1, 1, 1, 0.65}),
            {n = G.UIT.R, config = {align = 'cm', minh = 0.12}, nodes = {}}
        }
        for _, area in ipairs(music.contexts) do
            local key = 'music_' .. area.key
            local selected = 1
            for index, option in ipairs(music.options) do
                if option.id == preferences[key] then selected = index end
            end
            contents[#contents + 1] = {n = G.UIT.R, config = {align = 'cm', padding = 0.06, minh = 0.9}, nodes = {
                {n = G.UIT.C, config = {align = 'cl', minw = 2.1}, nodes = {
                    {n = G.UIT.T, config = {text = area.label, scale = 0.32, colour = G.C.WHITE}}
                }},
                {n = G.UIT.C, config = {align = 'cm'}, nodes = {
                    create_option_cycle({options = labels, current_option = selected,
                        ref_table = preferences, ref_value = key, opt_callback = 'lua_natic_music_choice',
                        w = 3.3, h = 0.6, text_scale = 0.32, no_pips = true, colour = G.C.BLUE})
                }}
            }}
        end
        contents[#contents + 1] = {n = G.UIT.R, config = {align = 'cm', minh = 0.12}, nodes = {}}
        contents[#contents + 1] = {n = G.UIT.R, config = {align = 'cm', padding = 0.06}, nodes = {
            {n = G.UIT.C, config = {align = 'cl', minw = 2.1}, nodes = {
                {n = G.UIT.T, config = {text = 'Music volume', scale = 0.32, colour = G.C.WHITE}}
            }},
            create_slider({ref_table = G.SETTINGS.SOUND, ref_value = 'music_volume',
                min = 0, max = 100, decimal_places = 0, w = 3.6, h = 0.45,
                text_scale = 0.32, colour = G.C.BLUE})
        }}
        contents[#contents + 1] = text_row('Changes save automatically.', 0.27, {1, 1, 1, 0.65})
        contents[#contents + 1] = {n = G.UIT.R, config = {align = 'cm'}, nodes = {
            {n = G.UIT.T, config = {ref_table = status, ref_value = 'text', scale = 0.3, colour = G.C.RED}}
        }}
        G.SETTINGS.paused = true
        G.FUNCS.overlay_menu({definition = create_UIBox_generic_options({
            back_func = 'lua_natic_settings', contents = contents
        })})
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
                {n = G.UIT.R, config = {align = 'cm', padding = 0.08}, nodes = {
                    UIBox_button({label = {'Mods'}, button = 'lua_natic_mod_manager',
                        minw = 5.2, minh = 0.65, scale = 0.4, colour = G.C.BOOSTER})
                }},
                {n = G.UIT.R, config = {align = 'cm', padding = 0.08}, nodes = {
                    UIBox_button({label = {'Music'}, button = 'lua_natic_music_settings',
                        minw = 5.2, minh = 0.65, scale = 0.4, colour = G.C.BLUE})
                }},
                {n = G.UIT.R, config = {align = 'cm', padding = 0.08}, nodes = {
                    UIBox_button({label = {'Backgrounds'}, button = 'lua_natic_backgrounds',
                        minw = 5.2, minh = 0.65, scale = 0.4, colour = G.C.PALE_GREEN})
                }},
                {n = G.UIT.R, config = {align = 'cm', padding = 0.08}, nodes = {
                    UIBox_button({label = {'Settings'}, button = 'lua_natic_preferences',
                        minw = 5.2, minh = 0.65, scale = 0.4, colour = G.C.ORANGE})
                }},
                {n = G.UIT.R, config = {align = 'cm', minh = 0.15}, nodes = {}},
                text_row('Created by @WateryContinent', 0.32)
            }
        })})
    end
    G.FUNCS.lua_natic_preferences = function()
        status.text = ''
        G.SETTINGS.paused = true
        local function preference(args)
            args.w = 4.8
            args.scale = 0.34
            local toggle = create_toggle(args)
            toggle.config.padding = 0.04
            return toggle
        end
        G.FUNCS.overlay_menu({definition = create_UIBox_generic_options({
            back_func = 'lua_natic_settings',
            contents = {
                {n = G.UIT.R, config = {align = 'cm', padding = 0.04, minw = 5.4}, nodes = {
                    {n = G.UIT.T, config = {text = 'Settings', scale = 0.55, colour = G.C.UI.TEXT_LIGHT, shadow = true}}
                }},
                text_row('Version ' .. version .. ' - ' .. platform, 0.3),
                {n = G.UIT.R, config = {align = 'cm', minh = 0.08}, nodes = {}},
                preference({label = 'Enable menu cards', ref_table = preferences,
                    ref_value = 'enable_menu_cards', callback = save}),
                preference({label = 'Lua-natic title logo', ref_table = preferences,
                    ref_value = 'enable_title_logo', callback = save}),
                preference({label = 'Use Steamodded mod view', ref_table = preferences,
                    ref_value = 'use_smods_mod_view', callback = save}),
                preference({label = 'Use classic main menu', ref_table = main_menu.preferences,
                    ref_value = 'classic', callback = main_menu.save}),
                {n = G.UIT.R, config = {align = 'cm', padding = 0.02}, nodes = {
                    {n = G.UIT.T, config = {ref_table = status, ref_value = 'text', scale = 0.27, colour = G.C.RED}}
                }},
                {n = G.UIT.R, config = {align = 'cm', padding = 0.04}, nodes = {
                    {n = G.UIT.C, config = {align = 'cm', padding = 0.04}, nodes = {
                        UIBox_button({label = {'Save backups'}, button = 'lua_natic_backups',
                            minw = 2.5, minh = 0.55, scale = 0.33, colour = G.C.BLUE}),
                    }},
                    {n = G.UIT.C, config = {align = 'cm', padding = 0.04}, nodes = {
                        UIBox_button({label = {'Mod profiles'}, button = 'lua_natic_mod_profiles',
                            minw = 2.5, minh = 0.55, scale = 0.33, colour = G.C.GREEN}),
                    }},
                }},
                {n = G.UIT.R, config = {align = 'cm', padding = 0.04}, nodes = {
                    UIBox_button({label = {'Mobile shortcuts'}, button = 'lua_natic_shortcuts',
                        minw = 5.2, minh = 0.55, scale = 0.35, colour = G.C.ORANGE}),
                }},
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
