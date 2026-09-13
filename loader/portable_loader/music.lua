-- Scene-specific music choices without replacing the game's sound effects.
local M = {}
M.contexts = {
    {key = 'menu', label = 'Main menu', default = 'luanatic'},
    {key = 'shop', label = 'Shop', default = 'original'},
    {key = 'run', label = 'Regular play', default = 'original'},
    {key = 'boss', label = 'Boss blinds', default = 'original'},
    {key = 'packs', label = 'Booster packs', default = 'original'},
}
M.options = {
    {id = 'original', label = 'Original / mod music'},
    {id = 'luanatic', label = 'Lua-natic theme'},
    {id = 'music1', label = 'Balatro Main'},
    {id = 'music4', label = 'Balatro Shop'},
    {id = 'music5', label = 'Balatro Boss'},
    {id = 'music2', label = 'Balatro Tarot'},
    {id = 'music3', label = 'Balatro Planet'},
    {id = 'off', label = 'Off'},
}

local function context()
    if G.STATE == G.STATES.SPLASH then return end
    if G.STAGE == G.STAGES.MAIN_MENU then return 'menu' end
    if G.STAGE ~= G.STAGES.RUN then return end
    for _, key in ipairs({'booster_pack', 'booster_pack_sparkles', 'booster_pack_meteors'}) do
        if G[key] and not G[key].REMOVED then return 'packs' end
    end
    if G.shop and not G.shop.REMOVED then return 'shop' end
    if G.GAME.blind and G.GAME.blind.boss then return 'boss' end
    return 'run'
end

function M.install(preferences, runtime)
    if M.installed then return end
    M.installed = true
    local source, failed
    local focused, visible = true, true
    local function pause()
        if source and source:isPlaying() then source:pause() end
    end
    local focus = love.focus
    love.focus = function(active, ...)
        focused = active
        if not active then pause() end
        if focus then return focus(active, ...) end
    end
    local visibility = love.visible
    love.visible = function(active, ...)
        visible = active
        if not active then pause() end
        if visibility then return visibility(active, ...) end
    end

    local modulate = modulate_sound
    modulate_sound = function(dt, ...)
        local area = context()
        local choice = area and preferences['music_' .. area] or 'original'
        local previous = G.video_soundtrack
        -- Scripted video/cutscene audio takes precedence over theme settings.
        if previous ~= nil then choice = 'original' end
        if choice == 'luanatic' and not source and not failed then
            local ok, result = pcall(love.audio.newSource, 'portable_loader/music/main-menu.wav', 'stream')
            if ok then
                source = result
                source:setLooping(true)
                source:setPitch(1)
            else
                failed = true
                runtime.log('Lua-natic music unavailable; using original music: ' .. tostring(result))
            end
        end
        if choice == 'luanatic' and not source then choice = 'original' end
        if choice ~= 'original' then
            -- An empty desired track fades the game's music down, not its SFX.
            G.video_soundtrack = (choice == 'luanatic' or choice == 'off') and '' or choice
        end
        local ok, result = pcall(modulate, dt, ...)
        G.video_soundtrack = previous
        if not ok then error(result, 0) end
        if source then
            if choice == 'luanatic' then
                local sound = G.SETTINGS.SOUND
                local volume = G.F_MUTE and 0 or 0.6 * (sound.volume / 100) * (sound.music_volume / 100)
                source:setVolume(math.max(0, math.min(1, volume)))
                if focused and visible and volume > 0 then
                    if not source:isPlaying() then source:play() end
                else
                    pause()
                end
            else
                source:stop()
            end
        end
        return result
    end
end

return M
