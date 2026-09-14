-- Compact settings pages, without changing any other mod's menu geometry.
local M = {}

function M.install()
    if M.installed or not JokerDisplay or not JokerDisplay.config_tab then return end
    M.installed = true
    local display = JokerDisplay

    local function save()
        update_display()
        for _, area in pairs(display.get_display_areas()) do
            for _, card in pairs(area.cards or {}) do
                for _, key in ipairs({'joker_display', 'joker_display_small', 'joker_display_debuff'}) do
                    local box = card.children and card.children[key]
                    if box and box.UIRoot then
                        box.UIRoot.config.colour = display.get_background_colour()
                        box._canvas_dirty = true
                    end
                end
                if display.update_sticker_colours then display.update_sticker_colours(card) end
            end
        end
    end
    local function toggle(label, key, config, width)
        return create_toggle({label = label, ref_table = config or display.config,
            ref_value = key, callback = save, w = width or 4.8, label_scale = 0.34})
    end
    local function page(nodes)
        return {n = G.UIT.ROOT, config = {align = 'cm', minw = 6.4, padding = 0.08}, nodes = nodes}
    end
    local function heading(label)
        return {n = G.UIT.R, config = {align = 'cm', padding = 0.08}, nodes = {
            {n = G.UIT.T, config = {text = label, scale = 0.35, colour = G.C.WHITE}}
        }}
    end

    display.config_tab = function()
        return page({create_tabs({snap_to_nav = true, tabs = {
            {label = 'Display', chosen = true, tab_definition_function = function()
                return page({
                    toggle('Enable JokerDisplay', 'enabled'),
                    toggle('Hide by default', 'hide_by_default'),
                    toggle('Hide empty panels', 'hide_empty'),
                    toggle('Show Joker count', 'joker_count'),
                    heading('Background opacity'),
                    create_slider({ref_table = display.config, ref_value = 'background_opacity',
                        min = 0, max = 1, decimal_places = 2, w = 4, h = 0.35,
                        callback = save, colour = G.C.BLUE})
                })
            end},
            {label = 'Rows', tab_definition_function = function()
                local columns = {}
                for _, mode in ipairs({{'Normal', 'default_rows'}, {'Collapsed', 'small_rows'}}) do
                    columns[#columns + 1] = {n = G.UIT.C, config = {align = 'cm', padding = 0.08}, nodes = {
                        heading(mode[1]),
                        toggle('Modifiers', 'modifiers', display.config[mode[2]], 2.7),
                        toggle('Reminders', 'reminder', display.config[mode[2]], 2.7),
                        toggle('Extras', 'extra', display.config[mode[2]], 2.7)
                    }}
                end
                return page({{n = G.UIT.R, config = {align = 'cm'}, nodes = columns}})
            end},
            {label = 'More', tab_definition_function = function()
                return page({
                    toggle('Disable collapsing', 'disable_collapse'),
                    toggle('Hide perishable counter', 'disable_perishable'),
                    toggle('Hide rental counter', 'disable_rental'),
                    toggle('Shift to hide (keyboard)', 'shift_to_hide'),
                    UIBox_button({label = {'Colours'}, button = 'joker_display_open_colour_picker',
                        minw = 4, minh = 0.6, scale = 0.35, colour = G.C.BLUE})
                })
            end}
        }})})
    end
end

return M
