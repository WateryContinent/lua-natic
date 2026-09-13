-- Larger card action buttons only; do not resize general menus or tooltips.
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

    local function labels(node, width)
        local config = node.config or {}
        if node.n == G.UIT.T then
            config.scale = math.max(config.scale or 0.4, 0.45)
        end
        if type(config.maxw) == 'number' then
            config.maxw = math.max(config.maxw, width - 0.2)
        end
        for _, child in pairs(node.nodes or {}) do labels(child, width) end
    end

    local function enlarge(node, card, width, pack)
        local config = node.config or {}
        local found = false
        if config.ref_table == card and (actions[config.button] or checks[config.func]) then
            config.minw = math.max(config.minw or 0, width)
            if config.maxw then config.maxw = math.max(config.maxw, config.minw) end
            if config.w then config.w = math.max(config.w, config.minw) end
            config.minh = math.max(config.minh or 0, pack and 1.0 or 0.95)
            if config.maxh then config.maxh = math.max(config.maxh, config.minh) end
            config.padding = math.max(config.padding or 0, 0.1)
            labels(node, config.minw)
            found = true
        end
        for _, child in pairs(node.nodes or {}) do
            if enlarge(child, card, width, pack) then found = true end
        end
        return found
    end

    local init = UIBox.init
    UIBox.init = function(self, args, ...)
        local config = args and args.config
        local card = config and (config.parent or config.major)
        if card and card.is and card:is(Card) and args.definition then
            local pack = card.area and card.area == G.pack_cards
            local width = pack and math.max(1.8, card.T.w - 0.15)
                or math.max(1.5, math.min(1.9, card.T.w * 0.8))
            if enlarge(args.definition, card, width, pack) then
                local side = config.align == 'cr' or config.align == 'cl'
                if side and G.ROOM_ATTACH then
                    local room = G.ROOM_ATTACH.T
                    local fits_right = card.T.x + card.T.w + width + 0.5 < room.x + room.w - 0.2
                    config.align = fits_right and 'cr' or 'cl'
                    config.offset = {x = fits_right and 0.12 or -0.12, y = 0}
                end
            end
        end
        return init(self, args, ...)
    end
end

return M
