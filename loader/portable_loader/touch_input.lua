-- Translate native touch events into the existing modded controller lifecycle.
local M = {}

function M.install()
    if M.installed then return M end
    M.installed = true
    local inspect = require('portable_loader.tap_inspect')
    local targets = require('portable_loader.drag_targets')
    local contacts, pending = {}, {}
    local owner, origin, gesture
    local function now() return love.timer.getTime() end
    local function scale() return G.TILESCALE * G.TILESIZE end
    local function is_card(node) return node and node.is and node:is(Card) end

    function M.feedback()
        if G.SETTINGS.rumble and love.system.vibrate then
            -- Standard LOVE duration API, not the mobile port's extra style argument.
            pcall(love.system.vibrate, 0.015)
        end
    end

    function M.cancel(keep_inspection)
        local controller = G.CONTROLLER
        owner, origin, gesture = nil, nil, nil
        pending, contacts = {}, {}
        targets.cancel()
        inspect.cancel_touch()
        if not keep_inspection then inspect.dismiss() end
        if not controller then return end
        controller.lua_natic_cancel_touch = true
        controller.lua_natic_touch_gesture = nil
        controller.L_cursor_queue = nil
        controller.is_cursor_down = false
        local card = controller.dragging.target
        if card and not card.REMOVED then
            card.states.drag.is = false
            card:stop_drag()
        end
        controller.dragging.target, controller.dragging.prev_target = nil, nil
        for _, field in ipairs({'cursor_down', 'cursor_up', 'clicked', 'released_on'}) do
            controller[field].target = nil
            controller[field].handled = true
        end
        controller.lua_natic_cancel_touch = nil
    end

    local function observe(kind, id, x, y)
        if inspect.observe_touch(kind, id, x, y) then return true end
        if kind == 'touchpressed' then
            if contacts[id] then return end
            local occupied = next(contacts) ~= nil
            contacts[id] = true
            if occupied or owner or gesture or #pending > 0 then return end
            owner, origin = id, {x = x, y = y, peak = 0}
            pending[#pending + 1] = {kind = 'press', x = x, y = y, time = now(), peak = 0}
        elseif kind == 'touchmoved' or kind == 'touchreleased' then
            if kind == 'touchreleased' then contacts[id] = nil end
            if id ~= owner then return end
            local dx, dy = x - origin.x, y - origin.y
            origin.peak = math.max(origin.peak, math.sqrt(dx * dx + dy * dy))
            local sample = {kind = kind == 'touchreleased' and 'release' or 'move',
                x = x, y = y, time = now(), peak = origin.peak}
            if sample.kind == 'move' and pending[#pending] and pending[#pending].kind == 'move' then
                pending[#pending] = sample
            else
                pending[#pending + 1] = sample
            end
            if kind == 'touchreleased' then owner, origin = nil, nil end
        end
    end

    -- Balatro's run loop consumes touchpressed without calling its LOVE handler.
    -- Observe, but do not remove/reorder, native events before that filtering.
    local poll = love.event.poll
    love.event.poll = function(...)
        local iterator, state, control = poll(...)
        return function(s, cursor)
            while true do
                local name, a, b, c, d, e, f = iterator(s, cursor)
                if not name then return end
                cursor = name
                local consumed = false
                if name == 'touchpressed' or name == 'touchmoved' or name == 'touchreleased' then
                    consumed = observe(name, a, b, c)
                end
                if not consumed then return name, a, b, c, d, e, f end
            end
        end, state, control
    end
    for _, name in ipairs({'touchpressed', 'touchmoved', 'touchreleased'}) do
        local event_name, previous = name, love[name]
        love[name] = function(id, x, y, ...)
            if observe(event_name, id, x, y) then return end
            if previous then return previous(id, x, y, ...) end
        end
    end

    -- SDL also sends mouse events for touches. Never transact twice for one finger.
    local mousepressed, mousereleased, mousemoved = love.mousepressed, love.mousereleased, love.mousemoved
    local function touch_busy() return gesture or owner or #pending > 0 or next(contacts) end
    love.mousepressed = function(x, y, button, istouch, ...)
        if istouch or touch_busy() then return end
        if mousepressed then return mousepressed(x, y, button, istouch, ...) end
    end
    love.mousereleased = function(x, y, button, istouch, ...)
        if istouch or touch_busy() then return end
        if mousereleased then return mousereleased(x, y, button, istouch, ...) end
    end
    love.mousemoved = function(x, y, dx, dy, istouch, ...)
        if istouch or touch_busy() then return end
        if mousemoved then return mousemoved(x, y, dx, dy, istouch, ...) end
    end

    local position = Controller.set_cursor_position
    Controller.set_cursor_position = function(self, ...)
        local result = position(self, ...)
        if gesture and self.HID.touch then
            self.cursor_position.x, self.cursor_position.y = gesture.x, gesture.y
            G.CURSOR.T.x, G.CURSOR.T.y = gesture.x / scale(), gesture.y / scale()
            G.CURSOR.VT.x, G.CURSOR.VT.y = G.CURSOR.T.x, G.CURSOR.T.y
        end
        return result
    end

    local set_hid = Controller.set_HID_flags
    Controller.set_HID_flags = function(self, ...)
        local was_touch = self.HID.touch
        local result = set_hid(self, ...)
        if gesture and not self.HID.touch then M.cancel() end
        if was_touch ~= self.HID.touch then
            for _, area in pairs(G.I.CARDAREA) do area:set_ranks() end
        end
        return result
    end

    local function blocked(controller)
        if G.screenwipe or controller.locks.frame or controller.lock_input then return true end
        for _, locked in pairs(controller.locks) do
            if locked and not G.SETTINGS.paused then return true end
        end
        return false
    end
    local function changed()
        return gesture and (gesture.game ~= G.GAME or gesture.state ~= G.STATE
            or gesture.stage ~= G.STAGE or gesture.overlay ~= G.OVERLAY_MENU
            or gesture.paused ~= G.SETTINGS.paused or gesture.scale ~= scale()
            or (gesture.target and gesture.target.REMOVED)
            or (is_card(gesture.target) and gesture.area ~= gesture.target.area))
    end
    local function hold()
        if gesture and not gesture.dragged and not gesture.held and gesture.elapsed >= 0.2 then
            gesture.held = true
            if is_card(gesture.target) then inspect.show(gesture.target, true) end
        end
    end

    local update = Controller.update
    Controller.update = function(self, dt, ...)
        if gesture and (blocked(self) or changed()) then M.cancel(true) end
        local starting = false
        if not gesture and pending[1] then
            local sample = table.remove(pending, 1)
            if sample.kind == 'press' and not blocked(self) then
                gesture = {x = sample.x, y = sample.y, started = sample.time,
                    elapsed = 0, distance = 0, dragged = false, held = false,
                    game = G.GAME, state = G.STATE, stage = G.STAGE,
                    overlay = G.OVERLAY_MENU, paused = G.SETTINGS.paused, scale = scale()}
                self:set_HID_flags('touch')
                self.lua_natic_touch_gesture = gesture
                self:queue_L_cursor_press(sample.x, sample.y)
                starting = true
            else
                M.cancel()
            end
        end
        if gesture and not starting then
            while pending[1] do
                local sample = table.remove(pending, 1)
                gesture.x, gesture.y = sample.x, sample.y
                gesture.distance = math.max(gesture.distance, sample.peak / gesture.scale)
                gesture.elapsed = sample.time - gesture.started
                if gesture.distance >= (G.MIN_CLICK_DIST or 0.1) then gesture.dragged = true end
                if sample.kind == 'release' then gesture.releasing = true; break end
            end
            if not gesture.releasing then gesture.elapsed = now() - gesture.started end
            if gesture.dragged then inspect.dismiss() else hold() end
            self.cursor_down.distance, self.cursor_down.duration = gesture.distance, gesture.elapsed
            if gesture.releasing then
                self:L_cursor_release(gesture.x, gesture.y)
                if self.is_cursor_down then M.cancel() end
            end
        end
        local result = update(self, dt, ...)
        if gesture then
            if starting then
                if not self.is_cursor_down then M.cancel(); return result end
                gesture.target = self.cursor_down.target
                gesture.area = is_card(gesture.target) and gesture.target.area or nil
            elseif gesture.releasing then
                local card = gesture.target
                -- Normal clicks already select through mod hooks and pin the
                -- description. Only fall back to inspection when no click ran;
                -- never bypass a mod's click.can restriction to force selection.
                if not gesture.clicked and not gesture.dragged and not gesture.held and not changed()
                    and not blocked(self) and is_card(card) and inspect.can_inspect(card) then
                    if inspect.tap(card) then M.feedback() end
                end
                gesture = nil
                self.lua_natic_touch_gesture = nil
            elseif changed() then
                M.cancel(true)
            end
        end
        return result
    end

    -- An out-and-back drag or long hold must not become a click on release.
    local click_card = Card.click
    Card.click = function(self, ...)
        local input = G.CONTROLLER.lua_natic_touch_gesture
        if input and input.target == self and (input.dragged or input.held) then return end
        if input and input.target == self then input.clicked = true end
        local result = click_card(self, ...)
        if input and input.target == self then M.feedback() end
        return result
    end
    local click_ui = UIElement.click
    UIElement.click = function(self, ...)
        local input = G.CONTROLLER.lua_natic_touch_gesture
        if input and (input.dragged or input.held) then return end
        return click_ui(self, ...)
    end

    local focus, visible, resize = love.focus, love.visible, love.resize
    love.focus = function(focused, ...)
        if not focused then M.cancel() end
        if focus then return focus(focused, ...) end
    end
    love.visible = function(shown, ...)
        if not shown then M.cancel() end
        if visible then return visible(shown, ...) end
    end
    love.resize = function(...)
        M.cancel()
        if resize then return resize(...) end
    end
    return M
end

return M
