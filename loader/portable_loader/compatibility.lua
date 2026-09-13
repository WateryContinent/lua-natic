-- Platform/lifecycle adapters kept separate from the unmodified upstream mods.
local M={}
function M.install(runtime)
    local load_game=love.load
    local base_say_stuff=Card_Character.say_stuff
    love.load=function(...)
        load_game(...)
        -- Slot counters can retain the drawable built while their reference
        -- was nil. Refresh that cache without changing the actual slot limits.
        local update_text=UIElement.update_text
        UIElement.update_text=function(self,...)
            local result=update_text(self,...)
            local c=self.config
            local ref=c and c.ref_table
            local key=c and c.ref_value
            if ref and ref.card_count~=nil and
                (key=='card_count' or key=='card_limit' or key=='true_card_limit') then
                local value=ref[key]
                if value==nil and key=='true_card_limit' then value=ref.card_limit end
                local text=value~=nil and tostring(value) or ''
                if c._lunatic_slot_text~=text or c._lunatic_slot_drawable~=c.text_drawable or c.text~=text then
                    c.text=text
                    local font=c.font or (c.lang or G.LANG).font
                    c.text_drawable=love.graphics.newText(font.FONT,{G.C.WHITE,text})
                    c._lunatic_slot_text=text
                    c._lunatic_slot_drawable=c.text_drawable
                end
            end
            return result
        end
        -- Steamodded renders deck skins using per-suit palettes rather than
        -- colourblind_option. Keep the global toggle connected to those skins.
        if SMODS and SMODS.DeckSkins and G.FUNCS.refresh_contrast_mode then
            local refresh_contrast=G.FUNCS.refresh_contrast_mode
            G.FUNCS.refresh_contrast_mode=function(...)
                local palette=G.SETTINGS.colourblind_option and 'hc' or 'lc'
                local collabs=G.SETTINGS.CUSTOM_DECK and G.SETTINGS.CUSTOM_DECK.Collabs or {}
                G.SETTINGS.colour_palettes=G.SETTINGS.colour_palettes or {}
                for suit,key in pairs(collabs) do
                    local skin=SMODS.DeckSkins[key]
                    -- Leave custom skins without the requested palette alone.
                    if skin and (skin.outdated or (skin.palette_map and skin.palette_map[palette])) then
                        G.SETTINGS.colour_palettes[suit]=palette
                    end
                end
                local result=refresh_contrast(...)
                if G.FUNCS.update_suit_colours then
                    for suit,key in pairs(collabs) do
                        if SMODS.DeckSkins[key] then
                            G.FUNCS.update_suit_colours(suit,key)
                        end
                    end
                end
                G:save_settings()
                return result
            end
        end
        if Cryptid and SMODS.Mods.Cryptid and SMODS.Mods.Cryptid.version=='0.5.12a' then
            local mod_say_stuff=Card_Character.say_stuff
            Card_Character.say_stuff=function(self,n,not_first,quip_key)
                if quip_key and SMODS.JimboQuips[quip_key] then
                    return mod_say_stuff(self,n,not_first,quip_key)
                end
                return base_say_stuff(self,n,not_first,quip_key)
            end
        end
        -- Cryptid 0.5.12a saves immediately for Madness only. Persist every
        -- confirmed gameset, including the intro-complete flag, via game APIs.
        if Cryptid and G.FUNCS.cry_gameset_confirm then
            local confirm=G.FUNCS.cry_gameset_confirm
            G.FUNCS.cry_gameset_confirm=function(...)
                local result=confirm(...)
                if G.PROFILES[G.SETTINGS.profile].cry_intro_complete then
                    G:save_progress()
                    G:save_settings()
                    G.FILE_HANDLER.force=true
                end
                return result
            end
        end
        local mods={}
        for id,mod in pairs(SMODS and SMODS.Mods or {}) do
            if mod.can_load then mods[#mods+1]=id..' '..tostring(mod.version) end
        end
        table.sort(mods)
        runtime.log('STARTUP COMPLETE; loaded '..table.concat(mods,', '))
        runtime.log('Save directory: '..love.filesystem.getSaveDirectory())
    end
    local handler=love.errorhandler or love.errhand
    local function on_error(message)
        runtime.log('RUNTIME ERROR: '..tostring(message)..'\n'..debug.traceback('',2))
        return handler(message)
    end
    love.errorhandler=on_error
    love.errhand=on_error
end
return M
