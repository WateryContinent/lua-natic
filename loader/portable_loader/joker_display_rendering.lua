-- Keep JokerDisplay's off-screen panels independent of card shader state.
local M = {}

function M.install()
    local box = JokerDisplayBox
    if M.installed or not box or type(box._update_canvas) ~= 'function'
        or type(box._draw_contents) ~= 'function' then return end
    M.installed = true

    local graphics = love.graphics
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
