-- Game-free placeholder. Use the installer to prepare your own game instead.
function love.load()
    love.window.setTitle('Lua-natic runtime')
end
function love.draw()
    love.graphics.printf('Lua-natic runtime\nSet LOVE_GAME_DIR to your installed game folder in Xcode.',
        30, 40, love.graphics.getWidth() - 60)
end
