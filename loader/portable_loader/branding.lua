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
    local saved = love.filesystem.read('portable_loader/settings.cfg')
    local title_enabled = not (saved and saved:match('enable_title_logo=false'))
    local title_sprites = setmetatable({}, {__mode = 'k'})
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
            self.lua_natic_title = {width = width, height = height, source = source,
                position = position and {x = position.x or 0, y = position.y or 0} or {x = 0, y = 0}}
            title_sprites[self] = true
            local replacement = title_enabled and logo_atlas()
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
        if self.lua_natic_title and args and args.offset then
            self.lua_natic_title.offset = {x = args.offset.x or 0, y = args.offset.y or 0}
        end
        if self.lua_natic_logo and args and args.offset then
            local adjusted = {}
            for key, value in pairs(args) do adjusted[key] = value end
            -- Small optical correction: move the artwork right, not the cards.
            adjusted.offset = {x = (args.offset.x or 0) + 0.1, y = args.offset.y or 0}
            args = adjusted
        end
        return set_alignment(self, args)
    end
    function M.set_title_logo(enabled)
        title_enabled = not not enabled
        for sprite in pairs(title_sprites) do
            if not sprite.REMOVED then
                local original = sprite.lua_natic_title
                local source = title_enabled and logo_atlas()
                    or G.ASSET_ATLAS[original.source.name] or original.source
                local width, height = original.width, original.height
                local replacement = title_enabled and source == atlas
                if replacement then
                    local fit = math.min(width / source.px, height / source.py)
                    width, height = source.px * fit, source.py * fit
                end
                local dx, dy = (sprite.T.w - width) / 2, (sprite.T.h - height) / 2
                sprite.T.x, sprite.T.y = sprite.T.x + dx, sprite.T.y + dy
                sprite.VT.x, sprite.VT.y = sprite.VT.x + dx, sprite.VT.y + dy
                sprite.T.w, sprite.T.h, sprite.VT.w, sprite.VT.h = width, height, width, height
                sprite.atlas = source
                sprite.scale = {x = source.px, y = source.py}
                sprite.scale_mag = math.min(source.px / width, source.py / height)
                sprite.lua_natic_logo = replacement
                sprite:set_sprite_pos(replacement and {x = 0, y = 0} or original.position)
                if original.offset and sprite.alignment then
                    sprite.alignment.offset = {x = original.offset.x + (replacement and 0.1 or 0),
                        y = original.offset.y}
                    sprite:align_to_major()
                end
            end
        end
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
