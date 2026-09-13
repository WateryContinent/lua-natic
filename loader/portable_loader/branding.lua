local M = {}

function M.install()
    if M.installed then return end
    M.installed = true
    local logo_path = 'portable_loader/branding/logo.png'
    local icon_path = 'portable_loader/branding/icon.png'
    if love.system.getOS() == 'OS X'
        and love.filesystem.getInfo('portable_loader/branding/icon-macos.png') then
        icon_path = 'portable_loader/branding/icon-macos.png'
    end
    local atlas
    local function logo_atlas()
        if not love.filesystem.getInfo(logo_path) then return nil end
        if not atlas then
            local image = love.graphics.newImage(logo_path)
            image:setFilter('linear', 'linear')
            local width, height = image:getDimensions()
            atlas = {name = 'lua_natic_logo', image = image, px = width, py = height}
        end
        G.ASSET_ATLAS.lua_natic_logo = atlas
        return atlas
    end

    local init = Sprite.init
    Sprite.init = function(self, x, y, width, height, source, position, ...)
        if source and (source.name == 'balatro' or source == G.ASSET_ATLAS.balatro) then
            local replacement = logo_atlas()
            if replacement then
                -- Preserve the title's original bounding box and centre anchor.
                local scale = math.min(width / replacement.px, height / replacement.py)
                local fitted_w, fitted_h = replacement.px * scale, replacement.py * scale
                x, y = x + (width - fitted_w) / 2, y + (height - fitted_h) / 2
                width, height, source = fitted_w, fitted_h, replacement
                position = {x = 0, y = 0}
                self.lua_natic_logo = true
            end
        end
        return init(self, x, y, width, height, source, position, ...)
    end
    local set_alignment = Sprite.set_alignment
    Sprite.set_alignment = function(self, args)
        if self.lua_natic_logo and args and args.offset then
            local adjusted = {}
            for key, value in pairs(args) do adjusted[key] = value end
            -- Small optical correction: move the artwork right, not the cards.
            adjusted.offset = {x = (args.offset.x or 0) + 0.1, y = args.offset.y or 0}
            args = adjusted
        end
        return set_alignment(self, args)
    end
    local reset = Sprite.reset
    Sprite.reset = function(self, ...)
        if self.lua_natic_logo then logo_atlas() end
        return reset(self, ...)
    end

    local load = love.load
    love.load = function(...)
        load(...)
        if love.window and love.window.setIcon and love.filesystem.getInfo(icon_path) then
            love.window.setIcon(love.image.newImageData(icon_path))
        end
    end
end

return M
