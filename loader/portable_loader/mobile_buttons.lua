-- Card transactions use drag targets on mobile, not floating action buttons.
local M = {}

function M.install()
    if M.installed then return end
    M.installed = true
    local actions = {
        use_card = true, sell_card = true, buy_from_shop = true,
        redeem_from_shop = true, open_booster = true,
    }
    local checks = {
        can_use_consumeable = true, can_select_card = true, select_button_check = true,
        can_sell_card = true, can_buy = true, buy_button_check = true,
        can_buy_and_use = true, buy_and_use_button_check = true,
        can_redeem = true, can_open = true,
    }
    local function no_action() end
    local function passive(node)
        if node.states then
            node.states.visible = false
            for _, key in ipairs({'drag', 'click', 'hover', 'collide', 'release_on', 'focus'}) do
                if node.states[key] then node.states[key].can = false end
            end
        end
        for _, child in pairs(node.children or {}) do passive(child) end
    end
    local function hide(box)
        if not box or box.REMOVED then return end
        -- Keep config for mods, but ignore Card.draw re-enabling visible.
        box.draw, box.drag = no_action, no_action
        passive(box)
    end
    local function card_actions(card)
        return card.area and (card.area == G.pack_cards or card.area == G.jokers
            or card.area == G.consumeables or card.area == G.shop_jokers
            or card.area == G.shop_booster or card.area == G.shop_vouchers)
    end
    local function hide_card_buttons(card)
        if not card_actions(card) or not card.children then return end
        for _, key in ipairs({'use_button', 'sell_button', 'buy_button', 'buy_and_use_button'}) do
            hide(card.children[key])
        end
    end
    local function contains_action(node, card)
        local config = node.config or {}
        if config.ref_table == card and (actions[config.button] or checks[config.func]) then return true end
        for _, child in pairs(node.nodes or {}) do
            if contains_action(child, card) then return true end
        end
        return false
    end
    local init = UIBox.init
    UIBox.init = function(self, args, ...)
        local result = init(self, args, ...)
        local config = args and args.config
        local card = config and (config.parent or config.major)
        if card and card.is and card:is(Card) and card_actions(card)
            and args.definition and contains_action(args.definition, card) then hide(self) end
        return result
    end
    local update = Card.update
    Card.update = function(self, ...)
        local result = update(self, ...)
        hide_card_buttons(self)
        return result
    end
    local draw = Card.draw
    Card.draw = function(self, ...)
        hide_card_buttons(self)
        return draw(self, ...)
    end
end

return M
