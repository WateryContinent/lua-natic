-- Keep descriptions open without replacing the game's modded card selection.
local M = {}

function M.install()
    if M.installed then return M end
    M.installed = true
    local pinned, inspection_touch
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
            and pinned.stage == G.STAGE
            and pinned.overlay == G.OVERLAY_MENU and pinned.paused == G.SETTINGS.paused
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

    function M.can_inspect(card)
        return eligible(card)
    end
    function M.tap(card)
        if not M.can_inspect(card) then return false end
        if pinned and pinned.card == card and valid() then M.dismiss() else M.show(card) end
        return true
    end

    function M.cancel_touch()
        inspection_touch = nil
    end

    local function actions_blocked()
        local controller = G.CONTROLLER
        if controller.locked or controller.lock_input or G.screenwipe
            or (G.GAME and (G.GAME.STOP_USE or 0) > 0) then return true end
        for _, locked in pairs(controller.locks or {}) do if locked then return true end end
        return false
    end

    local function inspect_at(x, y)
        local scale = G.TILESCALE * G.TILESIZE
        local point = {x = x / scale, y = y / scale}
        for _, name in ipairs({'pack_cards', 'shop_booster', 'shop_vouchers', 'shop_jokers', 'consumeables', 'jokers'}) do
            local area = G[name]
            if area and not area.REMOVED and (not area.states or area.states.visible ~= false) then
                for index = #(area.cards or {}), 1, -1 do
                    local card = area.cards[index]
                    if eligible(card) and card:collides_with_point(point) then return card end
                end
            end
        end
    end

    local function touch_valid(touch)
        return touch and eligible(touch.card) and touch.card.area == touch.area
            and touch.game == G.GAME and touch.stage == G.STAGE
            and touch.overlay == G.OVERLAY_MENU and touch.paused == G.SETTINGS.paused
    end

    -- Inspect while the transaction controller is locked without calling
    -- Card.click, highlighting cards, dragging, or clearing any game locks.
    function M.observe_touch(kind, id, x, y)
        local touch = inspection_touch
        if touch and touch.id == id then
            if kind == 'touchpressed' then return true end
            local dx, dy = x - touch.x, y - touch.y
            touch.moved = touch.moved or dx * dx + dy * dy > touch.threshold * touch.threshold
            if kind == 'touchreleased' then
                inspection_touch = nil
                if not touch.moved and not touch.held and touch_valid(touch) then M.tap(touch.card) end
            end
            return true
        end
        if kind ~= 'touchpressed' or touch or G.SETTINGS.paused or G.OVERLAY_MENU
            or G.STAGE ~= G.STAGES.RUN or not actions_blocked() then return false end
        local card = inspect_at(x, y)
        if not card then M.dismiss(); return false end
        if not G.CONTROLLER.HID.touch then G.CONTROLLER:set_HID_flags('touch') end
        inspection_touch = {id = id, card = card, area = card.area, game = G.GAME,
            stage = G.STAGE, overlay = G.OVERLAY_MENU, paused = G.SETTINGS.paused,
            x = x, y = y, started = love.timer.getTime(),
            threshold = math.max(8, (G.MIN_CLICK_DIST or 0.1) * G.TILESCALE * G.TILESIZE)}
        return true
    end

    -- Cryptid removes popups directly in Card.move instead of using
    -- stop_hover, and normally excludes pack cards from force_popup.
    -- A touch-pinned description must survive that path independently of
    -- selection and without changing other highlighted cards.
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
        local touch = inspection_touch
        if touch then
            local down = false
            for _, id in ipairs(love.touch.getTouches()) do if id == touch.id then down = true; break end end
            if not down or not touch_valid(touch) then
                inspection_touch = nil
            elseif not touch.moved and not touch.held and love.timer.getTime() - touch.started >= 0.2 then
                touch.held = true
                M.show(touch.card)
            end
        end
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
