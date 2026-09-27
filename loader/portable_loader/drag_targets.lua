-- Mobile action zones, implemented against the desktop game's modded callbacks.
local M = {}

function M.is_shop_card(card)
    return card and card.area and G.STATE == G.STATES.SHOP
        and (card.area == G.shop_jokers or card.area == G.shop_vouchers
            or card.area == G.shop_booster)
end

function M.install()
    if M.installed then return M end
    M.installed = true
    local active, zones = nil, {}
    local checks = {
        buy = {'can_buy', 'buy_from_shop', 'b_buy'},
        buy_and_use = {'can_buy_and_use', 'buy_from_shop', 'b_buy'},
        redeem = {'can_redeem', 'use_card', 'b_redeem'},
        open = {'can_open', 'use_card', 'b_open'},
        sell = {'can_sell_card', 'sell_card', 'b_sell'},
        use = {'can_use_consumeable', 'use_card', 'b_use'},
        select = {'can_select_card', 'use_card', 'b_select'},
    }

    local function clear()
        for _, zone in ipairs(zones) do
            if not zone.box.REMOVED then zone.box:remove() end
        end
        active, zones = nil, {}
    end
    M.cancel = clear

    local function available()
        local controller = G.CONTROLLER
        return controller and G.GAME and G.STAGE == G.STAGES.RUN
            and not controller.lua_natic_cancel_touch
            and not G.SETTINGS.paused and not G.OVERLAY_MENU
            and not controller.locked and not controller.lock_input
            and not (G.GAME.STOP_USE and G.GAME.STOP_USE > 0)
    end

    local function kinds(card)
        if not card or card.REMOVED or not card.ability or not card.area then return {} end
        if M.is_shop_card(card) then
            -- Cryptid's Equilibrium deck mixes card types across shop areas.
            -- The area says where it is sold, not what buying it must do.
            if card.ability.set == 'Voucher' then return {'redeem'} end
            if card.ability.set == 'Booster' then return {'open'} end
            return card.ability.consumeable and {'buy', 'buy_and_use'} or {'buy'}
        elseif card.area == G.jokers then
            return {'sell'}
        elseif card.area == G.consumeables then
            return {'sell', 'use'}
        elseif card.area == G.pack_cards then
            return card.ability.consumeable and card.ability.set ~= 'Planet'
                and {'use'} or {'select'}
        end
        return {}
    end

    local function permitted(card, kind)
        if not available() or card._lunatic_buy_pending or card.lua_natic_drag_sell_pending then return false end
        local eligible = false
        for _, candidate in ipairs(kinds(card)) do
            if candidate == kind then eligible = true; break end
        end
        local spec = checks[kind]
        if not eligible or not spec or not G.FUNCS[spec[1]] or not G.FUNCS[spec[2]] then return false end
        -- Desktop callbacks expect a button-like object, not the mobile card argument.
        local button = {config = {ref_table = card, id = kind},
            states = {visible = true}, UIBox = {states = {visible = true}, alignment = {offset = {x = 0, y = 0}}}}
        G.FUNCS[spec[1]](button)
        return button.config.button == spec[2], button
    end

    local function passive(node)
        if node.states then
            for _, key in ipairs({'drag', 'click', 'hover', 'collide', 'release_on'}) do
                if node.states[key] then node.states[key].can = false end
            end
        end
        for _, child in pairs(node.children or {}) do passive(child) end
    end

    local function rectangle(card, kind)
        if not (G.jokers and G.consumeables and G.deck and G.ROOM_ATTACH) then return end
        local jokers, consumables, deck = G.jokers.T, G.consumeables.T, G.deck.T
        if kind == 'buy' or kind == 'redeem' or kind == 'open' then
            return {x = jokers.x, y = jokers.y - 0.1,
                w = consumables.x + consumables.w - jokers.x, h = jokers.h + 0.3}
        elseif kind == 'sell' then
            local area = card.area == G.jokers and consumables or jokers
            return {x = area.x, y = area.y - 0.1, w = area.w, h = area.h + 0.3}
        elseif kind == 'select' and G.play then
            local area = G.play.T
            return {x = area.x, y = area.y - 1, w = area.w, h = area.h + 0.5}
        else
            local top = consumables.y + consumables.h + 0.35
            return {x = deck.x, y = top, w = math.max(1.5, deck.w), h = math.max(1.5, deck.y - top - 0.3)}
        end
    end

    local function make_zone(card, kind)
        local rect = rectangle(card, kind)
        if not rect then return end
        local room = G.ROOM_ATTACH.T
        rect.w, rect.h = math.min(rect.w, room.w - 0.4), math.min(rect.h, room.h - 0.4)
        rect.x = math.max(room.x + 0.2, math.min(rect.x, room.x + room.w - rect.w - 0.2))
        rect.y = math.max(room.y + 0.2, math.min(rect.y, room.y + room.h - rect.h - 0.2))
        local display = {price = ''}
        local rows = {{n = G.UIT.R, config = {align = 'cm', maxw = rect.w - 0.25}, nodes = {
            {n = G.UIT.T, config = {text = localize(checks[kind][3]), scale = 0.5, colour = G.C.WHITE, shadow = true}}
        }}}
        if kind == 'buy_and_use' then
            rows[#rows + 1] = {n = G.UIT.R, config = {align = 'cm', maxw = rect.w - 0.25}, nodes = {
                {n = G.UIT.T, config = {text = localize('b_and_use'), scale = 0.35, colour = G.C.WHITE}}
            }}
        end
        if kind ~= 'use' and kind ~= 'select' then
            rows[#rows + 1] = {n = G.UIT.R, config = {align = 'cm', maxw = rect.w - 0.25}, nodes = {
                {n = G.UIT.T, config = {ref_table = display, ref_value = 'price', scale = 0.4, colour = G.C.WHITE}}
            }}
        end
        local box = UIBox({definition = {n = G.UIT.ROOT, config = {
            align = 'cm', padding = 0.08, r = 0.12, minw = rect.w - 0.16,
            minh = rect.h - 0.16, colour = G.C.GREEN, shadow = true,
        }, nodes = rows}, config = {align = 'tli', major = G.ROOM_ATTACH,
            offset = {x = rect.x - room.x, y = rect.y - room.y}, can_collide = false}})
        -- Use the attention layer: above the board, but below the dragged card.
        box.attention_text = true
        passive(box)
        passive(box.UIRoot)
        zones[#zones + 1] = {kind = kind, box = box, display = display}
    end

    function M.refresh(card)
        local controller = G.CONTROLLER
        if not available() or not controller.HID.touch or not controller.is_cursor_down
            or controller.dragging.target ~= card then clear(); return end
        local choices = kinds(card)
        if not choices[1] then clear(); return end
        if not active then
            local start, point = controller.cursor_down.T, G.CURSOR and G.CURSOR.T
            if not start or not point then return end
            local dx, dy = point.x - start.x, point.y - start.y
            local threshold = G.MIN_CLICK_DIST or 0.1
            if dx * dx + dy * dy < threshold * threshold then return end
        end
        local signature = table.concat(choices, ':')
        if not active or active.card ~= card or active.area ~= card.area or active.signature ~= signature then
            clear()
            active = {card = card, area = card.area, signature = signature}
            for _, kind in ipairs(choices) do make_zone(card, kind) end
        end
        for _, zone in ipairs(zones) do
            local allowed = permitted(card, zone.kind)
            local price = zone.kind == 'sell' and (card.facing == 'back' and '?' or card.sell_cost_label or card.sell_cost) or card.cost
            zone.display.price = localize('$') .. tostring(price or 0)
            local over = G.CURSOR and zone.box:collides_with_point(G.CURSOR.T)
            local colour = zone.kind == 'sell' and G.C.GOLD
                or zone.kind == 'use' and G.C.RED
                or zone.kind == 'buy_and_use' and G.C.ORANGE or G.C.GREEN
            zone.box.UIRoot.config.colour = not allowed and G.C.UI.BACKGROUND_INACTIVE
                or (over and G.C.BLUE or colour)
            zone.box.UIRoot.config.pulse_border = allowed and over or nil
        end
    end

    local drag = Card.drag
    Card.drag = function(self, ...)
        local result = drag(self, ...)
        M.refresh(self)
        return result
    end
    local update = Game.update
    Game.update = function(self, ...)
        local result = update(self, ...)
        local controller = G.CONTROLLER
        local card = controller and controller.dragging and controller.dragging.target
        if card then M.refresh(card) else clear() end
        return result
    end

    function M.take_drop(card, point)
        if not active or active.card ~= card then return false end
        if G.CONTROLLER.lua_natic_cancel_touch then clear(); return false end
        local kind
        if point and not G.CONTROLLER.is_cursor_down then
            for _, zone in ipairs(zones) do
                if not zone.box.REMOVED and zone.box:collides_with_point(point) then kind = zone.kind; break end
            end
        end
        clear()
        if not kind then return false end
        return true, function()
            local allowed, button = permitted(card, kind)
            if not allowed then return end
            -- Existing callbacks retain mod hooks, affordability/capacity checks,
            -- consumable rules and deferred purchase events.
            if kind == 'sell' then card.lua_natic_drag_sell_pending = true end
            local result = G.FUNCS[checks[kind][2]](button)
            if result == false and kind == 'sell' then card.lua_natic_drag_sell_pending = nil end
            if result ~= false then
                local tutorial = G.OVERLAY_TUTORIAL
                if tutorial and tutorial.button_listen == checks[kind][2] and G.FUNCS.tut_next then
                    G.FUNCS.tut_next()
                end
                local input = package.loaded['portable_loader.touch_input']
                if input and input.feedback then input.feedback() end
            end
        end
    end
    return M
end

return M
