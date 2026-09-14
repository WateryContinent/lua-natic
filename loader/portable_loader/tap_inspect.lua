-- Touch inspection stays separate from selection and transaction gestures.
local M = {}

function M.install()
    if M.installed then return M end
    M.installed = true
    local pinned
    local stop_hover, hover = Card.stop_hover, Card.hover

    local function eligible(card, hand)
        return card and not card.REMOVED and card.area and card.facing == 'front'
            and card.states.visible and not card.no_ui and not G.debug_tooltip_toggle
            and (hand or card.area ~= G.hand) and card.area ~= G.deck
            and card.area ~= G.play and card.area ~= G.discard and card.area ~= G.title_top
            and (G.STAGE == G.STAGES.RUN or G.OVERLAY_MENU)
    end
    local function valid()
        return pinned and eligible(pinned.card, pinned.hand) and G.CONTROLLER.HID.touch
            and pinned.area == pinned.card.area and pinned.game == G.GAME
            and pinned.stage == G.STAGE and pinned.state == G.STATE
            and pinned.overlay == G.OVERLAY_MENU and pinned.paused == G.SETTINGS.paused
            and not G.CONTROLLER.lua_natic_cancel_touch
            and not G.CONTROLLER.locked and not G.CONTROLLER.lock_input
            and not (G.GAME and G.GAME.STOP_USE and G.GAME.STOP_USE > 0)
    end
    function M.dismiss()
        local previous = pinned
        pinned = nil
        if previous and not previous.card.REMOVED then stop_hover(previous.card) end
    end
    local function passive(node)
        if node.states then
            for _, name in ipairs({'drag', 'click', 'hover', 'collide', 'release_on'}) do
                if node.states[name] then node.states[name].can = false end
            end
        end
        for _, child in pairs(node.children or {}) do passive(child) end
    end
    function M.show(card, hand)
        M.dismiss()
        if not eligible(card, hand) then return end
        pinned = {card = card, hand = hand, area = card.area, game = G.GAME,
            stage = G.STAGE, state = G.STATE, overlay = G.OVERLAY_MENU, paused = G.SETTINGS.paused}
        if not valid() then M.dismiss(); return end
        hover(card)
        if card.children.h_popup then
            -- Moveable:drag calls every child's drag method, even during a
            -- stationary hold and even when states.drag.can is false. UIBox's
            -- drag path calls move without dt. A pinned tooltip follows its
            -- parent through normal alignment; it must never enter that path.
            card.children.h_popup.drag = function() end
            passive(card.children.h_popup)
            passive(card.children.h_popup.UIRoot)
        else
            pinned = nil
        end
    end

    function M.is_inspect_only(card)
        return eligible(card) and (card.area == G.pack_cards or card.area == G.jokers
            or card.area == G.consumeables or card.area == G.shop_jokers
            or card.area == G.shop_booster or card.area == G.shop_vouchers)
    end
    function M.tap(card)
        if not M.is_inspect_only(card) then return false end
        if pinned and pinned.card == card and valid() then M.dismiss() else M.show(card) end
        return true
    end

    -- Cryptid removes popups directly in Card.move instead of using
    -- stop_hover, and normally excludes pack cards from force_popup.
    -- A touch-pinned description must survive that path without selecting
    -- the card or changing the behaviour of other highlighted cards.
    local force_popup = Card.force_popup
    if force_popup then
        Card.force_popup = function(self, ...)
            if pinned and pinned.card == self and valid() then return true end
            return force_popup(self, ...)
        end
    end
    local move = Card.move
    Card.move = function(self, ...)
        local result = move(self, ...)
        if pinned and pinned.card == self and valid() and self.children.h_popup then
            -- Cryptid also enables popup collisions on every move. Keep a
            -- pinned description passive so it cannot intercept the next tap.
            self.children.h_popup.drag = function() end
            passive(self.children.h_popup)
            passive(self.children.h_popup.UIRoot)
        end
        return result
    end

    local click = Card.click
    Card.click = function(self, ...)
        local close = pinned and pinned.card == self
        local result = click(self, ...)
        if G.CONTROLLER.HID.touch and eligible(self) then
            if close then M.dismiss() else M.show(self) end
        end
        return result
    end
    Card.hover = function(self, ...)
        if G.CONTROLLER.HID.touch then
            -- Native desktop hover timers are not touch-inspection gestures.
            -- Explicit taps and holds call the captured modded hover function.
            return
        end
        return hover(self, ...)
    end
    Card.stop_hover = function(self, ...)
        if pinned and pinned.card == self and valid() then return end
        return stop_hover(self, ...)
    end
    local press = Controller.L_cursor_press
    Controller.L_cursor_press = function(self, ...)
        local result = press(self, ...)
        if pinned and self.cursor_down.target ~= pinned.card then M.dismiss() end
        return result
    end
    local drag = Card.drag
    Card.drag = function(self, ...)
        if pinned then
            local controller = G.CONTROLLER
            local input = controller.lua_natic_touch_gesture
            local threshold = G.MIN_CLICK_DIST or 0.1
            local moving = input and input.target == self
                and (input.dragged or (input.distance or 0) >= threshold)
            local start, point = controller.cursor_down.T, G.CURSOR and G.CURSOR.T
            if not moving and start and point then
                local dx, dy = point.x - start.x, point.y - start.y
                moving = dx * dx + dy * dy >= threshold * threshold
            end
            if moving then M.dismiss() end
        end
        return drag(self, ...)
    end
    local update = Game.update
    Game.update = function(self, ...)
        local result = update(self, ...)
        if pinned and not valid() then M.dismiss() end
        return result
    end
    local remove = Card.remove
    Card.remove = function(self, ...)
        if pinned and pinned.card == self then M.dismiss() end
        return remove(self, ...)
    end
    return M
end

return M
