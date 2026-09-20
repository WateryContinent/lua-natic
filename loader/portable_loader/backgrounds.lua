-- Background presets and a self-contained preview; no gameplay timing changes.
local M = {}
local path = 'portable_loader/backgrounds.cfg'
local shader_key = 'lua_natic_background'

local function copy(values)
    local result = {}
    for i, value in ipairs(values) do result[i] = value end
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
        luanatic = {0.85, 0.035, 0.02, 0.015, 0.012, 0.015, 1, 0.72, 0.04, 1, 0.4, 700, 1.2, 5},
    }
    local cryptid = SMODS and SMODS.Mods and SMODS.Mods.Cryptid
    if cryptid and cryptid.can_load then
        local first = G.C.CRY_EXOTIC or {0.2, 0.8, 0.75}
        local second = G.C.DARK_EDITION or {0.2, 0.04, 0.48}
        builtins.cryptid = {first[1], first[2], first[3], second[1], second[2], second[3],
            0.04, 0.05, 0.11, 1, 0.4, 700, 1, 5}
    end
    local limits = {}
    for i = 1, 9 do limits[i] = {0, 1} end
    limits[10], limits[11], limits[12], limits[13], limits[14] =
        {0, 3}, {0, 1}, {64, 1400}, {0.5, 3}, {1, 5}
    local selected, custom, status = 'standard', {}, {text = ''}
    -- Skip the startup flash, as Balatro does when opening its main menu.
    -- Every preset shares this clock instead of inheriting a mod's uniforms.
    local editor, shader, failed, elapsed = nil, nil, false, 12
    local shield_until = 0
    local data = love.filesystem.read(path)
    if data then
        for line in data:gmatch('[^\r\n]+') do
            local key, value = line:match('^([%w_]+)=(.*)$')
            if key == 'selected' then selected = value end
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
    if not builtins[selected] and not custom[selected] then selected = 'standard' end

    local function save()
        local lines = {'selected=' .. selected}
        for i = 1, 3 do
            local key = 'custom' .. i
            if custom[key] then
                local values = {}
                for j, value in ipairs(custom[key]) do values[j] = string.format('%.6f', value) end
                lines[#lines + 1] = key .. '=' .. table.concat(values, ',')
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
                        .. ' + vec3(0.5), 0.0, 1.0);\nreturn ret_col', 1)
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
        send('lua_natic_pixels', values[12])
        send('lua_natic_detail', values[14])
        for i = 1, 3 do
            local offset = (i - 1) * 3
            send('colour_' .. i, {values[offset + 1], values[offset + 2], values[offset + 3], 1})
        end
    end

    local draw_shader = Sprite.draw_shader
    Sprite.draw_shader = function(self, name, shadow, send, no_tilt, other, ms, mr, mx, my, custom_shader, tilt_shadow)
        if self == G.SPLASH_BACK and (name == 'background' or name == 'splash')
            and G.STATE ~= G.STATES.SPLASH
            and (selected ~= 'standard' or G.STAGE == G.STAGES.MAIN_MENU) then
            if get_shader() then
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
            if custom['custom' .. i] then ids[#ids + 1], labels[#labels + 1] = 'custom' .. i, 'Custom ' .. i end
        end
        return ids, labels
    end
    G.FUNCS.lua_natic_background_preset = function(args)
        local ids = presets()
        local choice = ids[args.to_key]
        if not choice or (choice ~= 'standard' and not get_shader()) then return end
        local previous = selected
        selected = choice
        if not save() then selected = previous end
    end
    G.FUNCS.lua_natic_backgrounds = function()
        local ids, labels = presets()
        local index = 1
        for i, id in ipairs(ids) do if id == selected then index = i end end
        G.FUNCS.overlay_menu({definition = create_UIBox_generic_options({
            back_func = 'lua_natic_settings', contents = {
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
        editor = nil
        shield_until = love.timer.getTime() + 0.2
        cancel_touch()
        G.FUNCS.lua_natic_backgrounds()
    end
    G.FUNCS.lua_natic_background_editor = function()
        if not get_shader() then G.FUNCS.lua_natic_backgrounds(); return end
        cancel_touch()
        editor = {values = copy(custom[selected] or builtins[selected]), colour = 1, slot = 1,
            logo = true, controls = {}, message = '', name = selected}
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
    local function text(label, x, y, size, colour)
        local g = love.graphics
        local factor = size / g.getFont():getHeight()
        g.setColor(colour or {1, 1, 1, 1})
        g.print(label, x, y, 0, factor, factor)
    end
    local draw = love.draw
    love.draw = function(...)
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
        g.setColor(0.06, 0.08, 0.08, 0.94)
        g.rectangle('fill', px, py, 330, 560, 12)
        editor.controls = {}
        local function button(label, x, y, width, callback, active)
            g.setColor(active and {0.8, 0.2, 0.08, 1} or {0.12, 0.28, 0.3, 1})
            g.rectangle('fill', x, y, width, 30, 6)
            text(label, x + 9, y + 6, 16)
            editor.controls[#editor.controls + 1] = {x = x, y = y, w = width, h = 30, action = callback}
        end
        text('Background preview', 20, 20, 23)
        button(editor.logo and 'Hide title logo' or 'Show title logo', 20, 55, 175,
            function() editor.logo = not editor.logo end)
        text('Background editor', px + 18, py + 16, 23)
        button('Base: ' .. editor.name .. '  >', px + 16, py + 52, 298, function()
            local ids, labels = presets()
            local index = 1
            for i, id in ipairs(ids) do if id == editor.name then index = i % #ids + 1; break end end
            editor.name = ids[index]
            editor.values = copy(custom[ids[index]] or builtins[ids[index]])
        end)
        for i = 1, 3 do
            local index = i
            button('Colour ' .. i, px + 16 + (i - 1) * 100, py + 94, 94,
                function() editor.colour = index end, editor.colour == i)
        end
        local function slider(label, index, y)
            local low, high = limits[index][1], limits[index][2]
            local value = editor.values[index]
            local integral = index == 12 or index == 14
            text(label, px + 18, y, 15)
            text(integral and tostring(math.floor(value + 0.5)) or string.format('%.2f', value), px + 268, y, 15)
            local x, width = px + 118, 136
            local fraction = (value - low) / (high - low)
            g.setColor(0.22, 0.29, 0.29, 1)
            g.rectangle('fill', x, y + 5, width, 8, 4)
            g.setColor(1, 0.6, 0.08, 1)
            g.rectangle('fill', x, y + 5, math.max(1, width * fraction), 8, 4)
            g.circle('fill', x + width * fraction, y + 9, 6)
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
        button('Save to: Custom ' .. editor.slot, px + 16, py + 426, 298,
            function() editor.slot = editor.slot % 3 + 1 end)
        text(editor.message, px + 18, py + 466, 13)
        button('Back', px + 16, py + 510, 94, close_editor)
        button('Save and use', px + 120, py + 510, 194, function()
            local key = 'custom' .. editor.slot
            local previous, values = selected, custom[key]
            selected, custom[key] = key, copy(editor.values)
            if save() then close_editor()
            else selected, custom[key] = previous, values; editor.message = status.text end
        end, true)
        g.pop()
    end

    local input_events = {mousepressed = true, mousereleased = true, mousemoved = true,
        touchpressed = true, touchreleased = true, touchmoved = true, wheelmoved = true,
        keypressed = true, keyreleased = true, textinput = true, textedited = true,
        gamepadpressed = true, gamepadreleased = true, gamepadaxis = true,
        joystickpressed = true, joystickreleased = true, joystickaxis = true, joystickhat = true}
    local function input(name, a, b, c, d)
        if name == 'keypressed' and a == 'escape' then close_editor(); return end
        if not editor then return end
        local pointer, x, y, pressed, released
        if name:sub(1, 5) == 'touch' then
            pointer, x, y = a, b, c
            pressed, released = name == 'touchpressed', name == 'touchreleased'
        elseif name:sub(1, 5) == 'mouse' then
            if name ~= 'mousemoved' and (c ~= 1 or d) then return end
            pointer, x, y = 'mouse', a, b
            pressed, released = name == 'mousepressed', name == 'mousereleased'
        else return end
        local _, _, unit = layout()
        x, y = x / unit, y / unit
        if pressed and not editor.pointer then
            editor.pointer = pointer
            for _, control in ipairs(editor.controls) do
                if x >= control.x and x <= control.x + control.w and y >= control.y and y <= control.y + control.h then
                    editor.active = control
                    if control.slide then control.slide(x) end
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
                end
                if input_events[name] and (editor or love.timer.getTime() < shield_until) then
                    if editor then input(name, a, b, c, d) end
                else return name, a, b, c, d, e, f end
            end
        end, state, control
    end
end

return M
