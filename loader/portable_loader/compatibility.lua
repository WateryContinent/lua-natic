-- Platform/lifecycle adapters kept separate from the unmodified upstream mods.
local M={}
local version_text=love.filesystem.read('portable_loader/version.txt')
M.VERSION=version_text and version_text:match('%S+') or 'development'

local function cryptid_mobile_shader(source,runtime)
    if not source:find('MY_HIGHP_OR_MEDIUMP',1,true) then return source end
    local name
    for _,candidate in ipairs({'astral','glitched_b','glitched'}) do
        if source:find('vec2%s+'..candidate..'%s*;') then name=candidate; break end
    end
    if not name then return source end

    local function replace(before,after)
        local pattern=before:gsub('(%W)','%%%1')
        source=source:gsub(pattern,function() return after end)
    end
    if name=='astral' then
        -- Fragment screen coordinates use backing pixels, while the pointer
        -- can use logical points. Anchor the mobile glow to the card instead
        -- of letting DPI or the last touch position swamp its star field.
        replace('vec2 mouse_offset = (screen_coords.xy - mouse_screen_pos.xy)/screen_scale;',
            'vec2 mouse_offset = vec2(0.0);')
    elseif name=='glitched_b' then
        -- Keep the cubic seed within useful float integer precision, and
        -- never divide by the zero that the XOR noise can legitimately emit.
        replace('pow(randnum, 3.)','pow(mod2(randnum, 256.), 3.)')
        replace('mbx = (cx - 25.*sin(100./randnum))',
            'randnum = max(randnum, 1.0/256.0);\n        mbx = (cx - 25.*sin(100./randnum))')
        -- GLSL pow is undefined for negative bases, even with exponent 2.
        -- The mask's sine waves and rectangle distances are often negative.
        replace('pow(rectmask, 2.)','(rectmask * rectmask)')
        replace('pow(sin((23.-20.*randnum*randnum)*pow(sin(sin(cy*randnum) + pow(sin(cy*randnum),2.)),2.)),2.)',
            'lua_natic_square(sin((23.-20.*randnum*randnum)*lua_natic_square(sin(sin(cy*randnum) + lua_natic_square(sin(cy*randnum))))))')
        source=source:gsub('(vec4%s+effect%s*%()',
            'float lua_natic_square(float value) { return value * value; }\n\n%1',1)
    end

    -- High-precision uniforms alone do not give local noise calculations or
    -- helper parameters high precision on GLES. Qualify those explicitly;
    -- leave LOVE's effect/position signatures and existing uniforms intact.
    source=source:gsub('[^\r\n]+',function(line)
        if line:match('^%s*#') or line:match('^%s*//')
            or line:find('MY_HIGHP_OR_MEDIUMP',1,true)
            or line:match('%f[%w_]effect%s*%(')
            or line:match('%f[%w_]position%s*%(') then return line end
        for _,kind in ipairs({'float','number','vec2','vec3','vec4'}) do
            line=line:gsub('%f[%w_]'..kind..'(%s+[%a_][%w_]*)',
                'MY_HIGHP_OR_MEDIUMP '..kind..'%1')
        end
        return line
    end)
    runtime.log('Mobile Cryptid shader: applied precision and math fixes to '..name)
    return source
end

local function install_shader_compatibility(runtime)
    local platform=love.system.getOS()
    local mobile=platform=='iOS' or platform=='Android'
    local new_shader=love.graphics.newShader
    love.graphics.newShader=function(source,...)
        if type(source)=='string' then
            local path=source:gsub('\\\\','/')
            if path=='resources/shaders/vortex.fs'
                or (mobile and (path=='resources/shaders/flame.fs'
                    or path:match('astral%.fs$') or path:match('glitched%.fs$')
                    or path:match('glitched_b%.fs$'))) then
                -- Source strings end in GLSL, not a filename. Only read paths.
                if not source:find('[\r\n]') then
                source=assert(love.filesystem.read(source))
                end
            end
            if mobile then source=cryptid_mobile_shader(source,runtime) end
            if source:find('vortex_amt',1,true) and source:find('effectRadius',1,true)
                and source:find('transform_projection',1,true) then
                -- Sprite vertices are texture-local, whereas love_ScreenSize
                -- is in backing pixels. Warp projected coordinates so the
                -- centre remains correct on desktop as well as mobile,
                -- including Retina and canvas transforms. Reversed
                -- smoothstep edges are undefined across graphics backends.
                source=[[
extern float vortex_amt;
#ifdef VERTEX
vec4 position(mat4 transform_projection, vec4 vertex_position)
{
    vec4 projected = transform_projection * vertex_position;
    vec2 size = max(love_ScreenSize.xy, vec2(1.0));
    float diagonal = length(size);
    vec2 uv = projected.xy / projected.w * vec2(1.0, -1.0) * size * 0.5 / diagonal;
    float effectRadius = max(0.001, 1.6 - 0.05 * vortex_amt);
    float effectAngle = 0.5 + 0.15 * vortex_amt;
    float distance_from_center = length(uv * vec2(size.x / size.y, 1.0));
    float influence = 1.0 - smoothstep(0.0, effectRadius, distance_from_center);
    float turn = effectAngle * influence;
    float sine = sin(turn);
    float cosine = cos(turn);
    vec2 warped = vec2(uv.x * cosine - uv.y * sine, uv.x * sine + uv.y * cosine);
    projected.xy = warped * vec2(1.0, -1.0) * (2.0 * diagonal) / size * projected.w;
    return projected;
}
#endif
]]
                runtime.log('Vortex ('..platform..'): using projected coordinates and defined falloff')
            end
            if mobile and source:find('MY_HIGHP_OR_MEDIUMP',1,true)
                and source:find('PIXEL_SIZE_FAC',1,true)
                and source:find('flame_up_vec',1,true) then
                local count=0
                for _,kind in ipairs({'float','vec2','vec4'}) do
                    local changes
                    source,changes=source:gsub(
                        '([\r\n][ \t]*)'..kind..'([ \t]+[%a_][%w_]*[ \t]*=)',
                        '%1MY_HIGHP_OR_MEDIUMP '..kind..'%2'
                    )
                    count=count+changes
                end
                -- Keep effect() and its parameters unchanged: LOVE supplies
                -- a forward declaration whose precision must still match.
                if count>0 then
                    runtime.log('Mobile flame shader: raised precision for '..count..' local calculations')
                end
            end
        end
        return new_shader(source,...)
    end
end


local function install_ios_menu_card_rendering(runtime)
    if love.system.getOS()~='iOS' then return end
    local draw_shader=Sprite.draw_shader
    local reported=false
    function Sprite:draw_shader(shader,shadow_height,send,no_tilt,other_obj,...)
        local card=self.role and self.role.draw_major
        local center=card and card.config and card.config.center
        local children=card and card.children
        if G.title_top and card and card.area==G.title_top and center and center.key=='c_base'
            and children and (self==children.center or self==children.front)
            and not shadow_height and not other_obj and (not shader or shader=='dissolve') then
            -- Only the decorative menu Ace's face bypasses the mobile shader.
            -- Shadow, seals, other title cards and all gameplay draws stay intact.
            love.graphics.push('all')
            love.graphics.setShader()
            love.graphics.setColor(1,1,1,math.max(0,1-math.min(1,math.abs(card.dissolve or 0))))
            local ok,err=pcall(self.draw_self,self)
            love.graphics.pop()
            if not ok then error(err,0) end
            if not reported then
                reported=true
                runtime.log('iOS menu Ace: using plain face rendering')
            end
            return
        end
        return draw_shader(self,shader,shadow_height,send,no_tilt,other_obj,...)
    end
end

local function install_shop_rate_compatibility(runtime)
    local create_shop_card = create_card_for_shop
    create_card_for_shop = function(...)
        -- A continued run can predate a newly installed consumable type.
        -- Steamodded initializes rates for new runs, but its shop patches
        -- assume every registered type also has a rate in restored run data.
        local game = G and G.GAME
        local types = SMODS and SMODS.ConsumableTypes
        local buffer = SMODS and SMODS.ConsumableType and SMODS.ConsumableType.obj_buffer
        if game and types and buffer then
            for _, key in ipairs(buffer) do
                local rate_key = key:lower() .. '_rate'
                if game[rate_key] == nil then
                    local definition = types[key]
                    local rate = definition and definition.shop_rate or 0
                    game[rate_key] = rate
                    runtime.log('Initialized missing shop rate ' .. rate_key .. ' = ' .. tostring(rate))
                end
            end
        end
        return create_shop_card(...)
    end
end

local function activate_mobile()
    local platform=love.system.getOS()
    if platform~='iOS' and platform~='Android' then return false end
    G.F_MOBILE_UI=true
    G.F_QUIT_BUTTON=false
    G.F_VIDEO_SETTINGS=false
    G.F_DISCORD=false
    return true
end

local function install_mobile_controls()
    if not activate_mobile() then return end
    G.CONTROLLER:set_HID_flags('touch')
    local drag_targets=require('portable_loader.drag_targets').install()
    require('portable_loader.tap_inspect').install()
    require('portable_loader.mobile_buttons').install()

    local function shop_card(card)
        return G.shop_jokers and card.area==G.shop_jokers
            and G.STATE==G.STATES.SHOP and not G.SETTINGS.paused
    end

    local function draggable_shop_card(card)
        return G.CONTROLLER.HID.touch and card.area and not G.SETTINGS.paused
            and (drag_targets.is_shop_card(card) or card.area==G.pack_cards
                or card.area.config.type=='consumeable')
    end

    -- CardArea resets shop cards to non-draggable whenever it assigns ranks.
    -- Apply the mobile exception after that reset, not only in Card.update.
    local set_ranks=CardArea.set_ranks
    CardArea.set_ranks=function(self,...)
        local result=set_ranks(self,...)
        if self==G.shop_jokers or self==G.shop_vouchers or self==G.shop_booster
            or self==G.pack_cards or self.config.type=='consumeable' then
            for _,card in ipairs(self.cards) do
                if draggable_shop_card(card) then card.states.drag.can=true end
            end
        end
        return result
    end

    local update_card=Card.update
    Card.update=function(self,...)
        local result=update_card(self,...)
        if draggable_shop_card(self) then self.states.drag.can=true end
        if self.area~=G.shop_jokers then self._lunatic_buy_pending=nil end
        return result
    end

    -- All purchase paths share the same pending guard while the game's
    -- deferred purchase event is waiting to move the card.
    local buy=G.FUNCS.buy_from_shop
    G.FUNCS.buy_from_shop=function(e,...)
        local card=e and e.config and e.config.ref_table
        if not card or not shop_card(card) then return buy(e,...) end
        if card._lunatic_buy_pending then return false end
        card._lunatic_buy_pending=true
        local result=buy(e,...)
        if result==false then card._lunatic_buy_pending=nil end
        return result
    end

    local stop_drag=Card.stop_drag
    Card.stop_drag=function(self,...)
        local controller=G.CONTROLLER
        local point=controller.cursor_up and controller.cursor_up.T
        local targeted,perform=drag_targets.take_drop(self,point)
        local result=stop_drag(self,...)
        if targeted and perform then perform() end
        return result
    end
    require('portable_loader.touch_input').install()
    require('portable_loader.banner_touch').install()
    require('portable_loader.joker_display_settings').install()
end


-- Keep portable-loader controls in the game's existing Options menu.
local function install_menu(runtime)
    local platform=love.system.getOS()
    local mobile=platform=='iOS' or platform=='Android'

    local function mobile_mod_tiles(node)
        if not mobile or type(node)~='table' or not node.nodes then return end
        local config=node.config or {}
        local id=type(config.button)=='string' and config.button:match('^openModUI_(.+)$')
        if id and config.minw==4.25 and not config.page and not config._lunatic_mobile_tile then
            local mod=SMODS and SMODS.Mods and SMODS.Mods[id]
            if not mod then
                for _,entry in ipairs(SMODS and SMODS.mod_list or {}) do
                    if entry.id==id then mod=entry; break end
                end
            end
            if mod then
                -- These objects were allocated while building the definition.
                -- Remove them before replacing the oversized icon/marquee UI.
                local function release_objects(child)
                    if type(child)~='table' then return end
                    local object=child.config and child.config.object
                    if object and object.remove then object:remove() end
                    for _,sub in pairs(child.nodes or {}) do release_objects(sub) end
                end
                for _,child in pairs(node.nodes) do release_objects(child) end
                local labels={}
                local function label(text,scale,colour)
                    labels[#labels+1]={n=G.UIT.R,config={align='cl',padding=0.025,maxw=4.05},nodes={
                        {n=G.UIT.T,config={text=text,scale=scale,colour=colour or G.C.UI.TEXT_LIGHT,maxw=3}}
                    }}
                end
                local lines=SMODS.smart_line_splitter(tostring(mod.name or id),18,true)
                for index=1,math.min(2,#lines) do
                    label(lines[index]..(index==2 and #lines>2 and '...' or ''),0.42)
                end
                label(tostring(mod.version or 'Version not supplied'),0.28)
                local authors=mod.author
                if type(authors)=='table' then
                    local names={}
                    for _,name in ipairs(authors) do names[#names+1]=tostring(name) end
                    authors=table.concat(names,', ')
                end
                local author_lines=SMODS.smart_line_splitter(tostring(authors or 'Unknown'),20,true)
                label(localize('b_by')..' '..(author_lines[1] or 'Unknown')..(#author_lines>1 and '...' or ''),0.27)
                config.align='cl'
                config.minw=4.25
                config.maxw=4.25
                config.minh=1.4
                config.maxh=1.4
                config._lunatic_mobile_tile=true
                local atlas=SMODS.get_atlas(mod.prefix and mod.prefix..'_modicon' or 'modicon')
                    or SMODS.get_atlas('tags')
                local columns={{n=G.UIT.C,config={align='cl',minw=3,maxw=3},nodes=labels}}
                if atlas then
                    local ratio=(atlas.px or 1)/math.max(1,atlas.py or 1)
                    local width,height=0.9,0.9
                    if ratio>1 then height=height/ratio else width=width*ratio end
                    local icon=SMODS.create_sprite(0,0,width,height,atlas,{x=0,y=0})
                    for _,key in ipairs({'drag','hover','click','collide'}) do
                        if icon.states[key] then icon.states[key].can=false end
                    end
                    columns[#columns+1]={n=G.UIT.C,config={align='cm',minw=1.05},nodes={
                        {n=G.UIT.O,config={object=icon,w=width,h=height}}
                    }}
                end
                node.nodes={{n=G.UIT.R,config={align='cm'},nodes=columns}}
                return
            end
        end
        for _,child in pairs(node.nodes) do mobile_mod_tiles(child) end
    end


    -- Coordinate the independently-created version/status boxes as one stack.
    local init_box=UIBox.init
    local version_boxes=setmetatable({}, {__mode='v'})
    local version_origin={x=0,y=0}
    local function version_kind(node)
        if type(node)~='table' then return end
        local text=node.config and node.config.text
        if node.n==G.UIT.T and type(text)=='string' then
            if text==G.VERSION or text:match('^%d+%.%d+%.%d+[%w%.~%-]*%-FULL$') then return 'game' end
            if text:match('^Steamodded ') then return 'steamodded' end
            if text:match('%-MULTIPLAYER$') then return 'multiplayer' end
            if MP and MP.LOBBY and (text==localize('k_in_lobby')
                or text==localize('k_connected') or text==localize('k_warn_service')) then
                return 'status'
            end
        end
        for _,child in pairs(node.nodes or {}) do
            local kind=version_kind(child)
            if kind then return kind end
        end
    end
    local function stack_versions()
        local y=version_origin.y
        for _,kind in ipairs({'game','steamodded','multiplayer','lunatic','status'}) do
            local box=version_boxes[kind]
            if box and not box.REMOVED then
                local offset={x=version_origin.x,y=y}
                box.config.align='tri'
                box.config.major=G.ROOM_ATTACH
                box.config.offset=offset
                box:set_alignment({major=G.ROOM_ATTACH,type='tri',offset=offset,bond='Weak'})
                box:align_to_major()
                y=y+box.T.h+0.06
            end
        end
    end
    UIBox.init=function(self,args,...)
        local kind=args and args.lua_natic_version_kind
        if args and args.definition then
            if not kind and args.config and args.config.align=='tri'
                and args.config.major==G.ROOM_ATTACH then
                kind=version_kind(args.definition)
            end
            mobile_mod_tiles(args.definition)
        end
        local result=init_box(self,args,...)
        if kind then
            version_boxes[kind]=self
            if kind=='game' then
                local offset=args.config.offset or {}
                version_origin={x=offset.x or 0,y=offset.y or 0}
                local old=version_boxes.lunatic
                if old and not old.REMOVED then old:remove() end
                version_boxes.lunatic=UIBox({
                    lua_natic_version_kind='lunatic',
                    definition={n=G.UIT.ROOT,config={align='cr',colour=G.C.CLEAR},nodes={
                        {n=G.UIT.T,config={text='Lua-natic '..M.VERSION,
                            scale=0.3,colour=G.C.WHITE,shadow=true}}
                    }},
                    config={align='tri',major=G.ROOM_ATTACH,bond='Weak',offset={x=0,y=0}}
                })
            end
            stack_versions()
        end
        return result
    end

    local main_menu=create_UIBox_main_menu_buttons
    create_UIBox_main_menu_buttons=function(...)
        if mobile then G.F_QUIT_BUTTON=false end
        return main_menu(...)
    end

    local settings=create_UIBox_settings
    create_UIBox_settings=function(...)
        if mobile then G.F_VIDEO_SETTINGS=false end
        return settings(...)
    end

    local function mod_list()
        local mods={}
        for id,mod in pairs(SMODS and SMODS.Mods or {}) do
            if mod.can_load then
                mods[#mods+1]=tostring(id)..' '..tostring(mod.version or '')
            end
        end
        table.sort(mods)
        return mods
    end

    local function engine_version()
        local major,minor,revision=love.getVersion()
        return tostring(major)..'.'..tostring(minor)..'.'..tostring(revision)
    end

    local function text_row(text,scale)
        return {n=G.UIT.R,config={align='cm',padding=0.06},nodes={
            {n=G.UIT.T,config={text=text,scale=scale or 0.35,colour=G.C.UI.TEXT_LIGHT}}
        }}
    end

    local copied=false
    G.FUNCS.lunatic_menu=function()
        local mods=mod_list()
        local contents={
            text_row('Lua-natic',0.65),
            text_row('Version '..M.VERSION,0.3),
            text_row('Portable Lua mod loader'),
            text_row(platform..' | LOVE '..engine_version()),
            text_row('Loaded mods: '..tostring(#mods)),
            text_row('Lovely 0.9.0 format (partial support)',0.3),
        }
        if mobile then
            contents[#contents+1]=text_row('Swipe shop cards up, or drag them to their slots.',0.3)
        end
        if G.FUNCS.mods_button then
            contents[#contents+1]=UIBox_button{
                label={'Mods and settings'},button='mods_button',
                minw=5,colour=G.C.BLUE
            }
        end
        if love.system.setClipboardText then
            contents[#contents+1]=UIBox_button{
                label={copied and 'Diagnostics copied' or 'Copy diagnostics'},
                button='lunatic_copy_diagnostics',minw=5,colour=G.C.PALE_GREEN
            }
            contents[#contents+1]=text_row('Includes local save and log paths.',0.28)
        end
        contents[#contents+1]=text_row('Restart the app after changing mods.',0.3)
        G.SETTINGS.paused=true
        G.FUNCS.overlay_menu{
            definition=create_UIBox_generic_options{
                back_func='options',contents=contents
            }
        }
    end

    G.FUNCS.lunatic_copy_diagnostics=function()
        if not love.system.setClipboardText then return end
        local save=love.filesystem.getSaveDirectory()
        local mods=mod_list()
        local lines={
            'Lua-natic',
            'Version: '..M.VERSION,
            'Platform: '..platform,
            'LOVE: '..engine_version(),
            'Lovely format: 0.7.1 (partial support)',
            'Save directory: '..save,
            'Loader log: '..save..'/portable_loader/loader.log',
            'Loaded mods: '..tostring(#mods)
        }
        for _,mod in ipairs(mods) do lines[#lines+1]=mod end
        -- Do not copy log contents, generated source, or save contents.
        love.system.setClipboardText(table.concat(lines,'\n'))
        copied=true
        G.FUNCS.lunatic_menu()
    end

    -- Locate the standard settings button without depending on fixed UI indices.
    local function options_rows(node)
        if type(node)~='table' or type(node.nodes)~='table' then return end
        for _,child in pairs(node.nodes) do
            local button=type(child)=='table' and child.nodes and child.nodes[1]
            if button and button.config and button.config.button=='settings' then
                return node.nodes
            end
        end
        for _,child in pairs(node.nodes) do
            local rows=options_rows(child)
            if rows then return rows end
        end
    end

    local options=create_UIBox_options
    create_UIBox_options=function(...)
        local definition=options(...)
        local rows=options_rows(definition)
        if rows then
            -- Shift by explicit indices so optional nil rows stay intact.
            local last=0
            for index in pairs(rows) do
                if type(index)=='number' and index>last then last=index end
            end
            local settings_button=rows[1] and rows[1].nodes and rows[1].nodes[1]
            if settings_button and settings_button.config.focus_args then
                settings_button.config.focus_args.snap_to=false
            end
            for index=last,1,-1 do rows[index+1]=rows[index] end
            rows[1]=UIBox_button{
                id='lunatic_options',label={'Lua-natic'},button='lunatic_menu',
                minw=5,minh=1.15,scale=0.65,colour=G.C.BLUE,
                focus_args={snap_to=true}
            }
        else
            runtime.log('Lua-natic menu: settings button not found in Options')
        end
        copied=false
        return definition
    end
end

function M.install(runtime)
    if love.filesystem.getInfo('portable_loader/branding.lua') then
        require('portable_loader.branding').install()
    end
    install_shader_compatibility(runtime)
    install_ios_menu_card_rendering(runtime)
    install_menu(runtime)
    if love.filesystem.getInfo('portable_loader/settings.lua') then
        require('portable_loader.settings').install(M.VERSION, runtime)
    end
    local load_game=love.load
    local base_say_stuff=Card_Character.say_stuff
    love.load=function(...)
        activate_mobile()
        load_game(...)
        install_shop_rate_compatibility(runtime)
        require('portable_loader.joker_display_rendering').install()
        install_mobile_controls()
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
    local crash_info=require('portable_loader.crash_info')
    local function on_error(message)
        message=crash_info.decorate(message)
        pcall(runtime.log,'RUNTIME ERROR: '..message..'\n'..debug.traceback('',2))
        return handler(message)
    end
    love.errorhandler=on_error
    love.errhand=on_error
end
return M
