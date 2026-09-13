local M = {}

function M.install()
    if M.installed then return M end
    M.installed = true

    local banner = BANNERMOD
    if not banner or type(banner.handle_collection_click_card) ~= 'function' then
        return M
    end

    local ban_card = banner.handle_collection_click_card
    local function touch()
        return G.CONTROLLER and G.CONTROLLER.HID.touch
    end

    -- Keep Banner's optional left-click mode from banning on an inspection tap.
    banner.handle_collection_click_card = function(card, ...)
        if touch() then return false end
        return ban_card(card, ...)
    end

    local text_container = simple_text_container
    simple_text_container = function(key, ...)
        if touch() and (key == 'k_bannermod_directions_left'
            or key == 'k_bannermod_directions_right')
            and banner.view_type ~= 'tags' then
            G.localization.misc.dictionary.k_luanatic_banner_hold = {
                'Hold a card to', 'Ban / Unban it',
            }
            key = 'k_luanatic_banner_hold'
        end
        return text_container(key, ...)
    end

    local update = Controller.update
    Controller.update = function(self, ...)
        local result = update(self, ...)
        local input = self.lua_natic_touch_gesture
        if not touch() or not input or not input.held or input.dragged
            or input.luanatic_banner_handled or (input.elapsed or 0) < 0.65
            or not self.is_cursor_down or self.locked or self.lock_input
            or self.lua_natic_cancel_touch or (self.locks and self.locks.frame)
            or not G.OVERLAY_MENU or G.OVERLAY_MENU.REMOVED
            or not G.your_collection then return result end

        local card = input.target
        if not card or card.REMOVED or not card.is or not card:is(Card) then
            return result
        end
        local in_collection = false
        for _, area in ipairs(G.your_collection) do
            if not area.REMOVED and card.area == area then
                in_collection = true
                break
            end
        end
        if not in_collection then return result end

        -- One toggle per contact, through Banner's own persistence and pool logic.
        input.luanatic_banner_handled = true
        if ban_card(card) then
            local inspect = package.loaded['portable_loader.tap_inspect']
            if inspect then inspect.dismiss() end
            local controls = package.loaded['portable_loader.touch_input']
            if controls then controls.feedback() end
        end
        return result
    end

    return M
end

return M
