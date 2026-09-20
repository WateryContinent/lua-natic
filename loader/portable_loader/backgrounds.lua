-- Background presets and a self-contained preview; no gameplay timing changes.
local M = {}
local path = 'portable_loader/backgrounds.cfg'
local shader_key = 'lua_natic_background'
local utf8 = require('utf8')

local function theme_name(value)
    value = tostring(value or ''):gsub('[%z\1-\31\127]', ''):match('^%s*(.-)%s*$')
    if not utf8.len(value) then return '' end
    local cut = utf8.offset(value, 25)
    return cut and value:sub(1, cut - 1) or value
end

local function copy(values)
    local result = {}
    for i, value in ipairs(values) do result[i] = value end
    result.highlight_strength = values.highlight_strength
    return result
end

local function clamp(value, low, high)
    return math.max(low, math.min(high, value))
end

function M.install(runtime)
    if M.installed then return end
    M.installed = true
    -- RGB triples, speed, swirl, pixel density, contrast, detail iterations.
    local red, blue = G.C.RED, G.C.BLUE
    local standard = {red[1], red[2], red[3], blue[1], blue[2], blue[3],
        0.6 * 79 / 255, 0.6 * 99 / 255, 0.6 * 103 / 255, 1, 0.4, 700, 1, 5}
    local builtins = {
        standard = standard,
        luanatic = {0.38, 0.055, 0.045, 0.48, 0.29, 0.09, 0.024, 0.027, 0.032,
            0.55, 0.28, 700, 1, 5, highlight_strength = 0.12},
    }
    local cryptid = SMODS and SMODS.Mods and SMODS.Mods.Cryptid
    if cryptid and cryptid.can_load then
        local first = G.C.CRY_EXOTIC or {0.2, 0.8, 0.75}
        local second = G.C.DARK_EDITION or {0.2, 0.04, 0.48}
        builtins.cryptid = {first[1], first[2], first[3], second[1], second[2], second[3],
            0.04, 0.05, 0.11, 1, 0.4, 700, 1, 5}
    end
    local function refresh_cryptid()
        local values = builtins.cryptid
        if not values then return end
        local first, second = G.C.CRY_EXOTIC, G.C.DARK_EDITION
        for i = 1, 3 do
            if first then values[i] = first[i] end
            if second then values[i + 3] = second[i] end
            values[i + 6] = standard[i + 6]
        end
    end
    local limits = {}
    for i = 1, 9 do limits[i] = {0, 1} end
    limits[10], limits[11], limits[12], limits[13], limits[14] =
        {0, 3}, {0, 1}, {64, 1400}, {0.5, 3}, {1, 5}
    local selected, custom, names, status = 'standard', {}, {}, {text = ''}
    local highlights = {}
    local normalized_sprite, normalized_selection
    -- Skip the startup flash, as Balatro does when opening its main menu.
    -- Every preset shares this clock instead of inheriting a mod's uniforms.
    local editor, shader, failed, elapsed = nil, nil, false, 12
    local shield_until = 0
    local data = love.filesystem.read(path)
    if data then
        for line in data:gmatch('[^\r\n]+') do
            local key, value = line:match('^([%w_]+)=(.*)$')
            if key == 'selected' then selected = value end
            local glow = key and key:match('^glow_(custom[123])$')
            if glow then
                local strength = tonumber(value)
                if strength and strength >= 0 and strength <= 1 then highlights[glow] = strength end
            end
            local named = key and key:match('^name_(custom[123])$')
            if named then
                local decoded = value:gsub('%%(%x%x)', function(hex) return string.char(tonumber(hex, 16)) end)
                local label = theme_name(decoded)
                if label ~= '' then names[named] = label end
            end
            if key and key:match('^custom[123]$') then
                local values = {}
                for part in value:gmatch('[^,]+') do values[#values + 1] = tonumber(part) or false end
                local valid = #values == 14
                for i, number in ipairs(values) do
                    if type(number) ~= 'number' or number ~= number or not limits[i]
                        or number < limits[i][1] or number > limits[i][2] then valid = false end
                end
                if valid then values[14] = math.floor(values[14]); custom[key] = values end
            end
        end
    end
    for key, strength in pairs(highlights) do
        if custom[key] then custom[key].highlight_strength = strength end
    end
    if not builtins[selected] and not custom[selected] then selected = 'standard' end

    local function save()
        local lines = {'selected=' .. selected}
        for i = 1, 3 do
            local key = 'custom' .. i
            if custom[key] then
                local values = {}
                for j, value in ipairs(custom[key]) do values[j] = string.format('%.6f', value) end
                lines[#lines + 1] = key .. '=' .. table.concat(values, ',')
                if custom[key].highlight_strength ~= nil then
                    lines[#lines + 1] = 'glow_' .. key .. '=' .. string.format('%.6f', custom[key].highlight_strength)
                end
                if names[key] then
                    local encoded = names[key]:gsub('([^%w _%-])', function(char)
                        return string.format('%%%02X', char:byte())
                    end)
                    lines[#lines + 1] = 'name_' .. key .. '=' .. encoded
                end
            end
        end
        love.filesystem.createDirectory('portable_loader')
        local ok, err = love.filesystem.write(path, table.concat(lines, '\n') .. '\n')
        status.text = ok and '' or 'Could not save background settings.'
        if not ok then runtime.log(status.text .. ' ' .. tostring(err)) end
        return ok
    end

    local function get_shader()
        if shader or failed then return shader end
        local source, err = love.filesystem.read('resources/shaders/splash.fs')
        if source then
            local count
            source, count = source:gsub('#define%s+PIXEL_SIZE_FAC%s+[%d%.]+',
                'extern number lua_natic_pixels;\nextern number lua_natic_detail;\n'
                .. 'extern number lua_natic_contrast;\n'
                .. 'extern number lua_natic_highlights;\n'
                .. '#define PIXEL_SIZE_FAC max(32.0, lua_natic_pixels)', 1)
            if count == 1 then
                source, count = source:gsub('(for%s*%(%s*int%s+i%s*=%s*0%s*;%s*i%s*<%s*5%s*;%s*i%+%+%s*%)%s*{)',
                    '%1\nif (float(i) >= lua_natic_detail) break;', 1)
                if count == 1 then
                    local colour_count, contrast_count
                    source, colour_count = source:gsub('#define%s+BLACK[^\r\n]*',
                        'extern vec4 colour_3;\n#define BLACK colour_3', 1)
                    source, contrast_count = source:gsub('return%s+ret_col',
                        'ret_col.rgb = clamp((ret_col.rgb - vec3(0.5)) * lua_natic_contrast'
                        .. ' + vec3(0.5), 0.0, 1.0);\nmod_flash *= lua_natic_highlights;\nreturn ret_col', 1)
                    if colour_count == 1 and contrast_count == 1 then
                        local ok, result = pcall(love.graphics.newShader, source)
                        if ok then shader = result else err = result end
                    else err = 'Background colour definitions were not recognised.' end
                else err = 'Background detail loop was not recognised.' end
            else err = 'Background pixel size definition was not recognised.' end
        end
        if shader then
            G.SHADERS[shader_key] = shader
        else
            failed = true
            status.text = 'Custom backgrounds unavailable on this build.'
            runtime.log(status.text .. ' ' .. tostring(err))
        end
        return shader
    end

    local function uniforms(values)
        local function send(name, value)
            if shader:hasUniform(name) then shader:send(name, value) end
        end
        send('time', elapsed)
        send('vort_speed', values[11])
        send('mid_flash', 0)
        send('vort_offset', 0)
        send('lua_natic_contrast', values[13])
        send('lua_natic_highlights', values.highlight_strength or 1)
        send('lua_natic_pixels', values[12])
        send('lua_natic_detail', values[14])
        for i = 1, 3 do
            local offset = (i - 1) * 3
            send('colour_' .. i, {values[offset + 1], values[offset + 2], values[offset + 3], 1})
        end
    end

    local draw_shader = Sprite.draw_shader
    local function vanilla_settings()
        return {
            {name = 'time', val = elapsed}, {name = 'vort_speed', val = 0.4},
            {name = 'colour_1', val = {standard[1], standard[2], standard[3], 1}},
            {name = 'colour_2', val = {standard[4], standard[5], standard[6], 1}},
            {name = 'mid_flash', val = 0}, {name = 'vort_offset', val = 0},
        }
    end
    local function normalize_menu()
        if G.STAGE ~= G.STAGES.MAIN_MENU or G.STATE == G.STATES.SPLASH or not G.SPLASH_BACK then return end
        if normalized_sprite ~= G.SPLASH_BACK or normalized_selection ~= selected then
            G.SPLASH_BACK:define_draw_steps({{shader = 'splash', send = vanilla_settings()}})
            normalized_sprite, normalized_selection = G.SPLASH_BACK, selected
        end
    end
    local main_menu = Game.main_menu
    Game.main_menu = function(self, ...)
        local result = main_menu(self, ...)
        normalized_sprite = nil
        normalize_menu()
        return result
    end
    Sprite.draw_shader = function(self, name, shadow, send, no_tilt, other, ms, mr, mx, my, custom_shader, tilt_shadow)
        if self == G.SPLASH_BACK and (name == 'background' or name == 'splash')
            and G.STATE ~= G.STATES.SPLASH
            and (selected ~= 'standard' or G.STAGE == G.STAGES.MAIN_MENU) then
            if selected == 'standard' then
                return draw_shader(self, 'splash', shadow, vanilla_settings(), no_tilt, other, ms, mr, mx, my, true, tilt_shadow)
            elseif selected == 'cryptid' and builtins.cryptid then
                -- Cryptid animates these tables after startup. Read them at
                -- draw time, exactly as its own menu draw steps do, rather
                -- than rendering the initial (often black) palette snapshot.
                local cryptid_send = {
                    {name = 'time', val = G.TIMERS.REAL_SHADER or elapsed},
                    {name = 'vort_speed', val = 0.4},
                    {name = 'colour_1', val = G.C.CRY_EXOTIC or G.C.RED},
                    {name = 'colour_2', val = G.C.DARK_EDITION or G.C.BLUE},
                    {name = 'mid_flash', val = 0},
                    {name = 'vort_offset', val = 0},
                }
                return draw_shader(self, 'splash', shadow, cryptid_send, no_tilt, other, ms, mr, mx, my, true, tilt_shadow)
            elseif get_shader() then
                uniforms(custom[selected] or builtins[selected])
                return draw_shader(self, shader_key, shadow, nil, no_tilt, other, ms, mr, mx, my, true, tilt_shadow)
            end
            -- Even if custom shader compilation is unavailable, Standard must
            -- not silently become Cryptid's menu. Set every vanilla uniform.
            if G.STAGE == G.STAGES.MAIN_MENU then
                local vanilla = {
                    {name = 'time', val = elapsed}, {name = 'vort_speed', val = 0.4},
                    {name = 'colour_1', val = {standard[1], standard[2], standard[3], 1}},
                    {name = 'colour_2', val = {standard[4], standard[5], standard[6], 1}},
                    {name = 'mid_flash', val = 0}, {name = 'vort_offset', val = 0},
                }
                return draw_shader(self, 'splash', shadow, vanilla, no_tilt, other, ms, mr, mx, my, true, tilt_shadow)
            end
        end
        return draw_shader(self, name, shadow, send, no_tilt, other, ms, mr, mx, my, custom_shader, tilt_shadow)
    end

    local function presets()
        local ids, labels = {'standard'}, {'Standard'}
        if builtins.cryptid then ids[#ids + 1], labels[#labels + 1] = 'cryptid', 'Cryptid' end
        ids[#ids + 1], labels[#labels + 1] = 'luanatic', 'Lua-natic'
        for i = 1, 3 do
            if custom['custom' .. i] then
                ids[#ids + 1], labels[#labels + 1] = 'custom' .. i, names['custom' .. i] or 'Custom ' .. i
            end
        end
        return ids, labels
    end
    local function preset_label(id)
        local ids, labels = presets()
        for i, key in ipairs(ids) do if key == id then return labels[i] end end
        return id
    end
    G.FUNCS.lua_natic_background_preset = function(args)
        local ids = presets()
        local choice = ids[args.to_key]
        if not choice or (choice ~= 'standard' and choice ~= 'cryptid' and not get_shader()) then return end
        local previous = selected
        selected = choice
        if not save() then selected = previous end
        normalize_menu()
    end
    G.FUNCS.lua_natic_backgrounds = function()
        local ids, labels = presets()
        local index = 1
        for i, id in ipairs(ids) do if id == selected then index = i end end
        G.FUNCS.overlay_menu({definition = create_UIBox_generic_options({
            back_func = 'lua_natic_preferences', contents = {
                {n = G.UIT.R, config = {align = 'cm', padding = 0.15}, nodes = {
                    {n = G.UIT.T, config = {text = 'Backgrounds', scale = 0.65, colour = G.C.WHITE}}
                }},
                create_option_cycle({options = labels, current_option = index, w = 4.2,
                    opt_callback = 'lua_natic_background_preset', colour = G.C.BLUE}),
                UIBox_button({label = {'Edit background'}, button = 'lua_natic_background_editor',
                    minw = 4.5, colour = G.C.BLUE}),
                {n = G.UIT.R, config = {align = 'cm', padding = 0.1}, nodes = {
                    {n = G.UIT.T, config = {ref_table = status, ref_value = 'text', scale = 0.28, colour = G.C.WHITE}}
                }},
            }
        })})
    end

    local function cancel_touch()
        local input = package.loaded['portable_loader.touch_input']
        if input and input.cancel then input.cancel() end
    end
    local function close_editor()
        love.keyboard.setTextInput(false)
        editor = nil
        shield_until = love.timer.getTime() + 0.2
        cancel_touch()
        normalize_menu()
        G.FUNCS.lua_natic_backgrounds()
    end
    G.FUNCS.lua_natic_background_editor = function()
        if not get_shader() then G.FUNCS.lua_natic_backgrounds(); return end
        cancel_touch()
        refresh_cryptid()
        local slot = tonumber(selected:match('^custom([123])$')) or 1
        editor = {values = copy(custom[selected] or builtins[selected]), colour = 1, slot = slot,
            logo = true, controls = {}, message = '', name = selected,
            name_text = names['custom' .. slot] or 'Custom ' .. slot}
        if love.mouse then editor.hover_x, editor.hover_y = love.mouse.getPosition() end
    end

    local update = love.update
    love.update = function(dt, ...)
        local values = editor and editor.values or custom[selected] or builtins[selected]
        elapsed = elapsed + clamp(dt, 0, 0.1) * values[10]
        if update then return update(dt, ...) end
    end

    local function layout()
        local w, h = love.graphics.getDimensions()
        local unit = math.min(w / 1000, h / 600)
        return w, h, unit, w / unit - 350, (h / unit - 560) / 2
    end
    local function finish_number(cancel)
        local field = editor and editor.number_field
        if not field then return true end
        if cancel then
            editor.values[field.index] = field.original
        else
            local value = tonumber(field.text)
            local low, high = limits[field.index][1], limits[field.index][2]
            if not value or value ~= value or value < low or value > high then
                editor.message = 'Enter a number from ' .. low .. ' to ' .. high .. '.'
                return false
            end
            if field.index == 12 or field.index == 14 then value = math.floor(value + 0.5) end
            editor.values[field.index] = value
        end
        editor.number_field, editor.message = nil, ''
        love.keyboard.setTextInput(false)
        return true
    end
    local function number_text(value, integral)
        if integral then return tostring(math.floor(value + 0.5)) end
        return string.format('%.6f', value):gsub('0+$', ''):gsub('%.$', '')
    end
    local function edit_number_text(value)
        local field = editor.number_field
        value = value:gsub(',', '.')
        local candidate = field.replace and value or field.text .. value
        if #candidate > 12 or not candidate:match('^%d*%.?%d*$') then return end
        field.text, field.replace = candidate, false
        local number = tonumber(candidate)
        local low, high = limits[field.index][1], limits[field.index][2]
        if number and number >= low and number <= high then
            editor.values[field.index] = (field.index == 12 or field.index == 14)
                and math.floor(number + 0.5) or number
            editor.message = 'Enter to apply; Escape to cancel.'
        else
            editor.message = 'Enter a number from ' .. low .. ' to ' .. high .. '.'
        end
    end
    local function text(label, x, y, size, colour)
        local g = love.graphics
        local factor = size / g.getFont():getHeight()
        g.setColor(0, 0, 0, 0.45)
        g.print(label, x + 1, y + 2, 0, factor, factor)
        g.setColor(colour or G.C.WHITE)
        g.print(label, x, y, 0, factor, factor)
    end
    local draw = love.draw
    love.draw = function(...)
        normalize_menu()
        if not editor then return draw(...) end
        local g = love.graphics
        local w, h, unit, px, py = layout()
        g.push('all')
        g.origin()
        g.setScissor()
        g.setStencilTest()
        g.setBlendMode('alpha')
        uniforms(editor.values)
        g.setShader(shader)
        g.setColor(1, 1, 1, 1)
        g.rectangle('fill', 0, 0, w, h)
        g.setShader()
        local logo = G.SPLASH_LOGO
        if editor.logo and logo and logo.atlas and logo.atlas.image and logo.sprite
            and logo.sprite.getViewport then
            local _, _, lw, lh = logo.sprite:getViewport()
            local available = (px - 30) * unit
            local size = math.min(available * 0.9 / lw, h * 0.8 / lh)
            g.draw(logo.atlas.image, logo.sprite, (available - lw * size) / 2, (h - lh * size) / 2, 0, size, size)
        end
        g.scale(unit)
        g.setFont(G.LANG.font.FONT)
        local function rect(x, y, width, height, colour, corner)
            local r = math.min(corner or 5, width / 2, height / 2)
            g.setColor(colour)
            g.rectangle('fill', x + r, y, width - 2 * r, height)
            g.rectangle('fill', x, y + r, width, height - 2 * r)
            g.rectangle('fill', x + r / 2, y + r / 2, width - r, height - r)
        end
        local function centred(label, x, y, width, size, colour)
            local font = g.getFont()
            local measured = font:getWidth(label) * size / font:getHeight()
            if measured > width - 12 then size = size * (width - 12) / measured end
            measured = font:getWidth(label) * size / font:getHeight()
            text(label, x + (width - measured) / 2, y, size, colour)
        end
        local function contains(x, y, width, height, point_x, point_y)
            return point_x and point_y and point_x / unit >= x and point_x / unit <= x + width
                and point_y / unit >= y and point_y / unit <= y + height
        end
        local function face(x, y, width, height, colour, focused)
            local hovered = contains(x, y, width, height + 4, editor.hover_x, editor.hover_y)
            local pressed = editor.active and editor.active.x == x and editor.active.y == y
                and contains(x, y, width, height + 4, editor.pointer_x, editor.pointer_y)
            local offset = pressed and 3 or (hovered and -1 or 0)
            local amount = pressed and 0.08 or (hovered and 0.20 or 0)
            local tint = {colour[1] + (1 - colour[1]) * amount,
                colour[2] + (1 - colour[2]) * amount,
                colour[3] + (1 - colour[3]) * amount, colour[4] or 1}
            rect(x, y + 4, width, height, {0.07, 0.11, 0.12, 1})
            if hovered or focused then
                rect(x - 1, y + offset - 1, width + 2, height + 2, G.C.WHITE)
            end
            rect(x, y + offset, width, height, tint)
            return offset
        end
        rect(px - 3, py + 6, 336, 560, {0.07, 0.10, 0.11, 0.8}, 8)
        rect(px - 3, py - 3, 336, 566, {0.66, 0.72, 0.74, 1}, 8)
        rect(px, py, 330, 560, {0.23, 0.31, 0.33, 1}, 7)
        rect(px + 10, py + 126, 310, 280, {0.12, 0.17, 0.18, 1}, 5)
        editor.controls = {}
        local function button(label, x, y, width, callback, colour)
            local offset = face(x, y, width, 30, colour or G.C.BLUE)
            centred(label, x, y + 6 + offset, width, 17)
            editor.controls[#editor.controls + 1] = {x = x, y = y, w = width, h = 34, action = function()
                if not finish_number() then return end
                editor.editing_name = false
                love.keyboard.setTextInput(false)
                callback()
            end}
        end
        text('Backgrounds', 20, 20, 25)
        button(editor.logo and 'Hide title logo' or 'Show title logo', 20, 55, 175,
            function() editor.logo = not editor.logo end)
        centred('Background editor', px + 12, py + 14, 306, 24)
        local function cycle_theme(direction)
            local ids, labels = presets()
            local index = 1
            for i, id in ipairs(ids) do if id == editor.name then index = (i - 1 + direction) % #ids + 1; break end end
            editor.name = ids[index]
            refresh_cryptid()
            editor.values = copy(custom[ids[index]] or builtins[ids[index]])
        end
        button('<', px + 16, py + 52, 30, function() cycle_theme(-1) end)
        button(preset_label(editor.name), px + 51, py + 52, 228, function() cycle_theme(1) end)
        button('>', px + 284, py + 52, 30, function() cycle_theme(1) end)
        for i = 1, 3 do
            local index = i
            button('Colour ' .. i, px + 16 + (i - 1) * 100, py + 94, 94,
                function() editor.colour = index end, editor.colour == i and G.C.RED or G.C.BLUE)
            local start = (i - 1) * 3
            rect(px + 53 + (i - 1) * 100, py + 119, 20, 4,
                {editor.values[start + 1], editor.values[start + 2], editor.values[start + 3], 1}, 0)
        end
        local function slider(label, index, y)
            local low, high = limits[index][1], limits[index][2]
            local value = editor.values[index]
            local integral = index == 12 or index == 14
            text(label, px + 18, y, 15)
            local field = editor.number_field
            local focused = field and field.index == index
            local lift = face(px + 262, y - 3, 49, 25, focused and G.C.BLUE or G.C.RED, focused)
            local displayed = focused and field.text
                or (integral and tostring(math.floor(value + 0.5)) or string.format('%.2f', value))
            if focused and not field.replace and math.floor(love.timer.getTime() * 2) % 2 == 0 then
                displayed = displayed .. '|'
            end
            centred(displayed, px + 262, y + 1 + lift, 49, 15,
                focused and field.replace and G.C.GOLD or G.C.WHITE)
            editor.controls[#editor.controls + 1] = {x = px + 262, y = y - 3, w = 49, h = 29,
                action = function()
                    if not finish_number() then return end
                    editor.editing_name = false
                    editor.number_field = {index = index, original = editor.values[index],
                        text = number_text(editor.values[index], integral), replace = true}
                    editor.message = label .. ': ' .. low .. '-' .. high .. '. Enter applies; Esc cancels.'
                    love.keyboard.setTextInput(true, (px + 262) * unit, (y - 3) * unit, 49 * unit, 25 * unit)
                end}
            local x, width = px + 118, 136
            local fraction = (value - low) / (high - low)
            rect(x, y + 4, width, 14, {0.07, 0.11, 0.12, 1}, 4)
            rect(x, y + 2, width, 13, {0.22, 0.29, 0.30, 1}, 4)
            rect(x, y + 2, math.max(1, width * fraction), 13, G.C.RED, 4)
            rect(x + width * fraction - 3, y, 6, 17, G.C.WHITE, 1)
            editor.controls[#editor.controls + 1] = {x = x - 6, y = y - 6, w = width + 12, h = 30,
                slide = function(point)
                    local next_value = low + clamp((point - x) / width, 0, 1) * (high - low)
                    editor.values[index] = integral and math.floor(next_value + 0.5) or next_value
                end}
        end
        local offset = (editor.colour - 1) * 3
        slider('Red', offset + 1, py + 140)
        slider('Green', offset + 2, py + 173)
        slider('Blue', offset + 3, py + 206)
        slider('Speed', 10, py + 249)
        slider('Swirl', 11, py + 282)
        slider('Pixels', 12, py + 315)
        slider('Contrast', 13, py + 348)
        slider('Detail', 14, py + 381)
        button('Save slot: ' .. editor.slot .. ' / 3', px + 16, py + 418, 298, function()
            editor.slot = editor.slot % 3 + 1
            editor.name_text = names['custom' .. editor.slot] or 'Custom ' .. editor.slot
        end)
        text('Name', px + 18, py + 465, 16)
        local name_lift = face(px + 78, py + 458, 236, 30,
            editor.editing_name and G.C.BLUE or {0.12, 0.17, 0.18, 1}, editor.editing_name)
        local caret = editor.editing_name and math.floor(love.timer.getTime() * 2) % 2 == 0 and '|' or ''
        centred(editor.name_text .. caret, px + 78, py + 464 + name_lift, 236, 16)
        editor.controls[#editor.controls + 1] = {x = px + 78, y = py + 458, w = 236, h = 30, action = function()
            if not finish_number() then return end
            editor.editing_name = true
            love.keyboard.setTextInput(true, (px + 78) * unit, (py + 458) * unit, 236 * unit, 30 * unit)
        end}
        text(editor.message, px + 18, py + 491, 12)
        button('Back', px + 16, py + 515, 94, close_editor, G.C.ORANGE)
        button('Save and use', px + 120, py + 515, 194, function()
            local key = 'custom' .. editor.slot
            local label = theme_name(editor.name_text)
            if label == '' then editor.message = 'Give this theme a name.'; return end
            local previous, values, old_name = selected, custom[key], names[key]
            selected, custom[key] = key, copy(editor.values)
            names[key] = label
            normalized_selection = nil
            if save() then close_editor()
            else selected, custom[key], names[key] = previous, values, old_name; editor.message = status.text end
        end, G.C.GREEN)
        g.pop()
    end

    local input_events = {mousepressed = true, mousereleased = true, mousemoved = true,
        touchpressed = true, touchreleased = true, touchmoved = true, wheelmoved = true,
        keypressed = true, keyreleased = true, textinput = true, textedited = true,
        gamepadpressed = true, gamepadreleased = true, gamepadaxis = true,
        joystickpressed = true, joystickreleased = true, joystickaxis = true, joystickhat = true}
    local function input(name, a, b, c, d)
        if not editor then return end
        if name == 'textinput' and editor.number_field then edit_number_text(a); return end
        if name == 'textinput' and editor.editing_name then
            local value = (editor.name_text .. a):gsub('[%z\1-\31\127]', '')
            if utf8.len(value) and utf8.len(value) <= 24 then editor.name_text = value; editor.message = '' end
            return
        end
        if name == 'keypressed' then
            if editor.number_field then
                local field = editor.number_field
                local shortcut = love.keyboard.isDown('lctrl', 'rctrl', 'lgui', 'rgui')
                if shortcut and a == 'a' then
                    field.replace = true
                elseif shortcut and a == 'v' then
                    edit_number_text(love.system.getClipboardText():match('^%s*(.-)%s*$'))
                elseif a == 'backspace' or a == 'delete' then
                    field.text = field.replace and '' or field.text:sub(1, -2)
                    field.replace = false
                elseif a == 'return' or a == 'kpenter' or a == 'tab' then
                    finish_number()
                elseif a == 'escape' then
                    finish_number(true)
                end
                return
            elseif editor.editing_name then
                if a == 'backspace' then
                    local last = utf8.offset(editor.name_text, -1)
                    if last then editor.name_text = editor.name_text:sub(1, last - 1) end
                elseif a == 'return' or a == 'kpenter' or a == 'escape' then
                    editor.editing_name = false
                    love.keyboard.setTextInput(false)
                end
                return
            elseif a == 'escape' then close_editor(); return end
        end
        local pointer, x, y, pressed, released
        if name:sub(1, 5) == 'touch' then
            pointer, x, y = a, b, c
            pressed, released = name == 'touchpressed', name == 'touchreleased'
            editor.hover_x, editor.hover_y = nil, nil
        elseif name:sub(1, 5) == 'mouse' then
            if name ~= 'mousemoved' and (c ~= 1 or d) then return end
            pointer, x, y = 'mouse', a, b
            pressed, released = name == 'mousepressed', name == 'mousereleased'
            if not editor.pointer or editor.pointer == 'mouse' then editor.hover_x, editor.hover_y = x, y end
        else return end
        if not editor.pointer or editor.pointer == pointer then editor.pointer_x, editor.pointer_y = x, y end
        local _, _, unit = layout()
        x, y = x / unit, y / unit
        if pressed and not editor.pointer then
            editor.pointer = pointer
            for _, control in ipairs(editor.controls) do
                if x >= control.x and x <= control.x + control.w and y >= control.y and y <= control.y + control.h then
                    editor.active = control
                    if control.slide then
                        if not finish_number() then editor.pointer, editor.active = nil, nil; return end
                        editor.editing_name = false
                        love.keyboard.setTextInput(false)
                        control.slide(x)
                    end
                    break
                end
            end
        elseif editor.pointer == pointer then
            local control = editor.active
            if control and control.slide then control.slide(x) end
            if released then
                editor.pointer, editor.active = nil, nil
                if control and control.action and x >= control.x and x <= control.x + control.w
                    and y >= control.y and y <= control.y + control.h then control.action() end
            end
        end
    end
    -- Consume editor input before Balatro and the touch adapter see it.
    local poll = love.event.poll
    love.event.poll = function(...)
        local iterator, state, control = poll(...)
        return function(s, previous)
            while true do
                local name, a, b, c, d, e, f = iterator(s, previous)
                previous = name
                if not name then return end
                if editor and ((name == 'focus' or name == 'visible') and not a or name == 'resize') then
                    editor.pointer, editor.active = nil, nil
                    editor.hover_x, editor.hover_y = nil, nil
                end
                if input_events[name] and (editor or love.timer.getTime() < shield_until) then
                    if editor then input(name, a, b, c, d) end
                else return name, a, b, c, d, e, f end
            end
        end, state, control
    end
end

return M
