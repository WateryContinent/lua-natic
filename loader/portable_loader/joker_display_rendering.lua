-- Keep JokerDisplay's off-screen panels independent of card shader state.
local M = {}

function M.install()
    local box = JokerDisplayBox
    if M.installed or not box or type(box._update_canvas) ~= 'function'
        or type(box._draw_contents) ~= 'function' then return end
    M.installed = true

    local graphics = love.graphics
    -- A definition can arrive after a card's first update, or change when a
    -- mod transforms/copies a Joker. Rebuild that card's nodes once, rather
    -- than keeping the initial empty display for the rest of the run.
    local update_display = Card.update_joker_display
    if update_display then
        Card.update_joker_display = function(card, force_update, force_reload, ...)
            local center = card.config and card.config.center
            local key = center and center.key
            local definition = key and JokerDisplay.Definitions[key]
            if not card._lua_natic_display_seen or card._lua_natic_display_key ~= key
                or card._lua_natic_display_definition ~= definition then
                force_reload = true
            end
            local result = update_display(card, force_update, force_reload, ...)
            card._lua_natic_display_seen = true
            card._lua_natic_display_key = key
            card._lua_natic_display_definition = key and JokerDisplay.Definitions[key]
            return result
        end
    end

    local function has_content(node)
        if not node or (node.states and node.states.visible == false) then return false end
        local config = node.config or {}
        if node.UIT == G.UIT.T then
            return (config.scale or 0.4) > 0 and node._text ~= nil
                and tostring(node._text):find('%S') ~= nil
        elseif node.UIT == G.UIT.O then
            local object = config.object
            if object and not object.REMOVED and (not object.states or object.states.visible ~= false) then
                if node._drawable then return node._drawable:getWidth() > 0 end
                if object.draw and object.T then return object.T.w > 0 and object.T.h > 0 end
            end
        end
        for _, child in ipairs(node.children or {}) do
            if has_content(child) then return true end
        end
        return false
    end
    local has_info = box.has_info
    box.has_info = function(self)
        -- The upstream flags describe populated rows, not visible content.
        -- Empty modifier rows must not leave black rectangles under Jokers
        -- which have no display definition.
        local populated = has_info(self)
        local visible = populated and has_content(self.UIRoot) or false
        local values = self.parent and self.parent.joker_display_values
        if values and self.joker_display_type ~= 'DEBUFF' then
            values.has_info = values.has_info or {}
            values.has_info[self.joker_display_type] = visible
        end
        return visible
    end
    -- Font/scale changes can replace a DynaText drawable without changing its
    -- string. The lightweight renderer otherwise keeps the old drawable.
    local refresh_text = box._refresh_text
    box._refresh_text = function(self, node)
        local object = node.config and node.config.object
        if node.UIT == G.UIT.T and node._drawable
            and node._drawable:getFont() ~= self:_font(node).FONT then
            node._text, node._source_width, node._drawable = nil, nil, nil
        elseif node.UIT == G.UIT.O and object then
            local focused = object.strings and object.strings[object.focused_string or 1]
            if focused then
                local font = focused.font or object.font or G.LANG.font
                local scale = (object.scale or 1) * (focused.entry_scale or 1)
                if node._font ~= font or node._object_scale ~= scale
                    or (object.joker_display_lightweight and node._drawable ~= object.drawable) then
                    node._text, node._source_width = nil, nil
                    if not object.joker_display_lightweight then node._drawable = nil end
                end
            end
        end
        return refresh_text(self, node)
    end

    -- Draw stepped corners with rectangles, not a concave polygon whose fill
    -- depends on the graphics backend's triangulation.
    local function panel(x, y, w, h, config)
        local resolution = config.render_res or config.res or
            (math.min(w, h) > 3.5 and 0.8 or math.min(w, h) > 0.3 and 0.6 or 0.15)
        local corner = math.min(4 * resolution / G.TILESIZE, w / 2, h / 2)
        graphics.rectangle('fill', x + corner, y, math.max(0, w - 2 * corner), h)
        graphics.rectangle('fill', x, y + corner, w, math.max(0, h - 2 * corner))
        graphics.rectangle('fill', x + corner / 2, y + corner / 2,
            math.max(0, w - corner), math.max(0, h - corner))
    end
    local draw_node = box._draw_node
    box._draw_node = function(self, node, pass)
        if node.states and node.states.visible == false then return end
        local config = node.config
        local object = config and config.object
        if node.UIT == G.UIT.O and not node._drawable and object and object.draw and object.VT then
            if pass ~= 'shapes' and not object.REMOVED and (not object.states or object.states.visible ~= false) then
                local vt, parallax = object.VT, object.layered_parallax
                local w, h = vt.w or 0, vt.h or 0
                if w > 0 and h > 0 then
                    object.VT = {x = 0, y = 0, w = w, h = h, r = 0, scale = 1}
                    object.layered_parallax = {x = 0, y = 0}
                    graphics.push('all')
                    graphics.translate(node.T.x, node.T.y)
                    local tile = G.TILESCALE * G.TILESIZE
                    graphics.scale(node.T.w / w / tile, node.T.h / h / tile)
                    local ok, err = pcall(object.draw, object)
                    graphics.pop()
                    object.VT, object.layered_parallax = vt, parallax
                    if not ok then error(err, 0) end
                end
            end
        elseif (node.UIT == G.UIT.C or node.UIT == G.UIT.R) and config.colour and config.r then
            if pass ~= 'text' and (config.colour[4] or 1) > 0.01 then
                graphics.setColor(JokerDisplay.get_display_colour(config.colour))
                panel(node.T.x, node.T.y, node.T.w, node.T.h, config)
            end
        else
            return draw_node(self, node, pass)
        end
        for _, child in ipairs(node.children or {}) do self:_draw_node(child, pass) end
    end
    box._draw_contents = function(self, width, height, pass)
        if pass ~= 'text' then
            graphics.setColor(self.UIRoot.config.colour or G.C.CLEAR)
            if self.UIRoot.config.r then panel(0, 0, width, height, self.UIRoot.config)
            else graphics.rectangle('fill', 0, 0, width, height) end
        end
        self:_draw_node(self.UIRoot, pass)
    end
    local update_canvas = box._update_canvas
    box._update_canvas = function(self, ...)
        graphics.push('all')
        graphics.setShader()
        graphics.setScissor()
        graphics.setStencilTest()
        graphics.setBlendMode('alpha', 'alphamultiply')
        local ok, result = pcall(update_canvas, self, ...)
        graphics.pop()
        if not ok then error(result, 0) end
        return result
    end

    box.draw = function(self)
        -- Visibility can change between the update and draw passes (flips,
        -- collapsing, missing definitions). Never leave a blank panel behind.
        if self._is_visible and not self:_is_visible() then return end
        if self.has_info and not self:has_info() then return end
        if not self.states.visible then return end
        self:_refresh_text(self.UIRoot)
        if self._layout_dirty then self:_calculate_layout() end
        add_to_drawhash(self)
        graphics.push('all')
        graphics.setShader()
        graphics.setBlendMode('alpha', 'alphamultiply')
        prep_draw(self, 1)
        if G.SETTINGS.GRAPHICS.texture_scaling == 2 then
            if self._canvas_dirty or not self.canvas or self._canvas_width ~= self.VT.w
                or self._canvas_height ~= self.VT.h then
                self:_update_canvas()
            end
            graphics.setColor(G.C.WHITE)
            -- Canvas pixels already contain alpha-multiplied colour.
            graphics.setBlendMode('alpha', 'premultiplied')
            local scale = 1 / (G.TILESIZE * self._canvas_scale)
            graphics.draw(self.canvas, 0, 0, 0, scale, scale)
            graphics.setBlendMode('alpha', 'alphamultiply')
            self:_draw_contents(self.VT.w, self.VT.h, 'text')
        else
            self:_draw_contents(self.VT.w, self.VT.h)
        end
        graphics.pop()
        graphics.pop()
    end
end

return M
