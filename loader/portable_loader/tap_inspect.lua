-- Persistent touch descriptions without replacing the desktop controller.
local M = {}

function M.install()
    if M.installed then return end
    M.installed = true
    local pinned
    local stop_hover = Card.stop_hover

    local function eligible(card)
        return card and not card.REMOVED and card.area and card.facing == 'front'
            and card.states.visible and not card.no_ui and not G.debug_tooltip_toggle
            and card.area ~= G.hand and card.area ~= G.deck and card.area ~= G.play
            and card.area ~= G.discard and card.area ~= G.title_top
            and (G.STAGE == G.STAGES.RUN or G.OVERLAY_MENU)
    end

    local function valid()
        return pinned and eligible(pinned.card) and G.CONTROLLER.HID.touch
            and pinned.area == pinned.card.area and pinned.game == G.GAME
            and pinned.stage == G.STAGE and pinned.state == G.STATE
            and pinned.overlay == G.OVERLAY_MENU and pinned.paused == G.SETTINGS.paused
            and not G.CONTROLLER.locked and not G.CONTROLLER.lock_input
            and not (G.GAME and G.GAME.STOP_USE and G.GAME.STOP_USE > 0)
    end

    local function clear()
        local previous = pinned
        pinned = nil
        if previous and not previous.card.REMOVED then
            stop_hover(previous.card)
        end
    end

    local function passive(node)
        if node.states then
            for _, name in ipairs({'drag', 'click', 'hover', 'collide', 'release_on'}) do
                if node.states[name] then node.states[name].can = false end
            end
        end
        for _, child in pairs(node.children or {}) do passive(child) end
    end

    local click = Card.click
    Card.click = function(self, ...)
        local close = pinned and pinned.card == self
        local result = click(self, ...)
        if G.CONTROLLER.HID.touch and eligible(self) then
            clear()
            if not close then
                pinned = {card = self, area = self.area, game = G.GAME,
                    stage = G.STAGE, state = G.STATE, overlay = G.OVERLAY_MENU,
                    paused = G.SETTINGS.paused}
                if valid() then
                    if not self.children.h_popup then self:hover() end
                    if self.children.h_popup then
                        -- The pinned description must not intercept the next tap or drag.
                        passive(self.children.h_popup)
                        passive(self.children.h_popup.UIRoot)
                    else
                        pinned = nil
                    end
                else
                    clear()
                end
            end
        end
        return result
    end

    Card.stop_hover = function(self, ...)
        -- Native touch release clears hover immediately; keep only the explicit
        -- tap selection alive, not every tooltip that happened to be hovered.
        if pinned and pinned.card == self and valid() then return end
        return stop_hover(self, ...)
    end

    local press = Controller.L_cursor_press
    Controller.L_cursor_press = function(self, ...)
        local result = press(self, ...)
        if pinned and self.cursor_down.target ~= pinned.card then clear() end
        return result
    end

    local drag = Card.drag
    Card.drag = function(self, ...)
        if pinned then
            local start, point = G.CONTROLLER.cursor_down.T, G.CURSOR and G.CURSOR.T
            if start and point then
                local dx, dy = point.x - start.x, point.y - start.y
                local threshold = G.MIN_CLICK_DIST or 0.1
                if dx * dx + dy * dy >= threshold * threshold then clear() end
            end
        end
        return drag(self, ...)
    end

    local update = Game.update
    Game.update = function(self, ...)
        local result = update(self, ...)
        if pinned and not valid() then clear() end
        return result
    end

    local remove = Card.remove
    Card.remove = function(self, ...)
        if pinned and pinned.card == self then clear() end
        return remove(self, ...)
    end

    local focus = love.focus
    love.focus = function(focused, ...)
        if not focused then clear() end
        if focus then return focus(focused, ...) end
    end
    local visible = love.visible
    love.visible = function(shown, ...)
        if not shown then clear() end
        if visible then return visible(shown, ...) end
    end
end

return M
