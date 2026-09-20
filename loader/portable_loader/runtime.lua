local M={}
local installed
function M.install(is_thread)
    if installed then return installed end
    if not love.filesystem then require('love.filesystem') end
    local fs=love.filesystem
    require('portable_loader.mod_storage').install(is_thread)
    local profiles
    if not is_thread and fs.getInfo('portable_loader/save_profiles.lua', 'file') then
        profiles=require('portable_loader.save_profiles').select(fs)
    end
    if not is_thread then
        require('portable_loader.save_backups').restore_pending()
    end
    local original={read=fs.read,load=fs.load,getInfo=fs.getInfo,getDirectoryItems=fs.getDirectoryItems,newThread=love.thread and love.thread.newThread,loadstring=loadstring,load=load}
    local aliases={}
    local function alias_path(path)
        if type(path)~='string' then return path end
        local prefix,rest=path:match('^([^/]+)/(.*)$')
        if aliases[prefix] then return aliases[prefix]..'/'..rest end
        return aliases[path] or path
    end
    function fs.read(a,b,...)
        if (a=='string' or a=='data') and type(b)=='string' then return original.read(a,alias_path(b),...) end
        return original.read(alias_path(a),b,...)
    end
    function fs.getInfo(path,...) return original.getInfo(alias_path(path),...) end
    -- AppleDouble sidecars retain the original extension, so asset scanners
    -- otherwise mistake ._*.fs / ._*.ogg / ._*.png for actual game resources.
    -- Filter centrally, including in worker threads and the nativefs adapter.
    function fs.getDirectoryItems(path)
        local entries=original.getDirectoryItems(alias_path(path))
        local visible={}
        for _,name in ipairs(entries) do
            if name:sub(1,2)~='._' and name~='__MACOSX' and name~='.DS_Store' then
                visible[#visible+1]=name
            end
        end
        return visible
    end
    local raw_compile=loadstring or load
    local clock=love.timer and love.timer.getTime or os.clock
    local started=clock()
    fs.createDirectory('portable_loader')
    local function log(message)
        message=('[Lua-natic +%.3fs] '):format(clock()-started)..tostring(message)
        print(message)
        fs.append(is_thread and 'portable_loader/threads.log' or 'portable_loader/loader.log',message..'\n')
    end
    if not is_thread then fs.createDirectory('portable_loader'); fs.write('portable_loader/loader.log','') end
    local engine=require('portable_loader.patches').new(fs,log)
    local register
    local function transform(source,name)
        if type(source)~='string' or source:byte(1)==27 then return source end
        local patched=engine:apply(name or '',source,register)
        if name=='=[lovely SMODS.preflight.core "src/preflight/core.lua"]' then
            -- Preflight scans absolute virtual paths and excludes its own
            -- directory by equality. A relative patch_dir makes it see itself
            -- as a second Steamodded installation.
            local path_count
            patched,path_count=patched:gsub('local lovely_path = %[%[(.-)%]%]',function(path)
                return 'local lovely_path = PORTABLE_LOVELY.nativefs.getNormalizedPath('..('%q'):format(path)..'):gsub("/+$", "") .. "/"'
            end,1)
            if path_count~=1 then error('Unsupported Steamodded preflight: cannot normalize its install path') end
            -- Preflight runs before main.lua is compiled, so rejected patches
            -- can be excluded immediately without restarting the native host.
            local needle='if handleConflicts() then return end'
            local at=patched:find(needle,1,true)
            if not at then error('Unsupported Steamodded preflight: cannot install safe patch exclusion') end
            patched=patched:sub(1,at-1)..'PORTABLE_LOVELY.exclude_mods(SMODS.Mods)'..patched:sub(at+#needle)
        end
        if name and name:find('src/game_object.lua',1,true) then
            -- Steamodded already has the shader source in memory. Its temporary
            -- file round-trip can fail on packaged/read-only or unwritable saves.
            -- Compile the source directly; shader errors still propagate normally.
            local temporary_shader=[[love%.filesystem%.write%(%s*self%.key%s*%.%.%s*["']%-temp%.fs["']%s*,%s*file%s*%)%s*G%.SHADERS%[self%.key%]%s*=%s*love%.graphics%.newShader%(%s*self%.key%s*%.%.%s*["']%-temp%.fs["']%s*%)%s*love%.filesystem%.remove%(%s*self%.key%s*%.%.%s*["']%-temp%.fs["']%s*%)]]
            local count
            patched,count=patched:gsub(temporary_shader,'G.SHADERS[self.key] = love.graphics.newShader(file)')
            if count>0 then log('Steamodded shaders: compiling directly from source, without temporary files') end
        end
        return patched
    end
    local function compile(source,name,mode,env)
        if name ~= nil then name=tostring(name) end
        if type(source)~='string' then return original.load(source,name,mode,env) end
        local ok,patched=pcall(transform,source,name)
        if not ok then return nil,patched end
        local fn,err=raw_compile(patched,name)
        if fn and env then if setfenv then setfenv(fn,env) else fn,err=original.load(patched,name,mode,env) end end
        if not fn then
            log('COMPILE ERROR '..tostring(err))
            fs.write('portable_loader/failed-source.lua',patched)
        end
        return fn,err
    end
    local nativefs=require('portable_loader.filesystem').new(fs,compile,profiles)
    if profiles then log('Save profile: '..profiles.identity..' ('..profiles.mode..')') end
    package.loaded.nativefs=nativefs
    package.preload.nativefs=function() return nativefs end
    package.loaded['SMODS.nativefs']=nativefs
    package.preload['SMODS.nativefs']=function() return nativefs end
    local lovely={version='0.9.0',mod_dir=fs.getSaveDirectory()..'/mods',implementation='portable-lua',capabilities={pattern=true,regex='source-code subset',copy=true,module=true,load_now=true,blacklist=true,reload_patches=false,zip_mods=false,native_libraries=false}}
    lovely.log_path=fs.getSaveDirectory()..'/portable_loader/loader.log'
    lovely.reload_patches=function() return false,'Reopen Lua-natic to reload patches; live native reload is not available.' end
    lovely.apply_patches=function(name,source) return transform(source,name) end
    lovely.set_var=function(key,value) engine.vars[key]=tostring(value) end
    lovely.get_var=function(key) return engine.vars[key] end
    lovely.remove_var=function(key) local old=engine.vars[key]; engine.vars[key]=nil; return old end
    package.loaded.lovely=lovely
    package.preload.lovely=function() return lovely end
    _G.lovely=lovely
    -- Optional online features are unavailable without a platform HTTPS backend.
    -- Keep this failure inside callers' pcall(require), not in game startup.
    package.preload['luajit-curl']=function() error('Lua-natic: native curl is unavailable; online mod features are disabled',0) end
    package.preload['SMODS.https']=function() error('Lua-natic: no portable HTTPS backend configured',0) end
    register=function(name,path,display,entry)
        if name=='nativefs' or name=='SMODS.nativefs' or name=='luajit-curl' or name=='SMODS.https' then return end
        if package.loaded[name] then return end
        package.preload[name]=function()
            if not engine:enabled(entry) then error('Module belongs to a rejected mod: '..name,0) end
            local source=assert(original.read(path))
            return assert(compile(source,('=[lovely %s "%s"]'):format(name,display)))()
        end
    end
    function _G.sendMessageToConsole(level,logger,message)
        log(tostring(level)..' '..tostring(logger)..': '..tostring(message))
    end
    _G.load=function(source,name,mode,env) return compile(source,name,mode,env) end
    if original.loadstring then _G.loadstring=function(source,name) return compile(source,name) end end
    function fs.load(path)
        local data,err=original.read(alias_path(path))
        if not data then return nil,err end
        return compile(data,'@'..path)
    end
    local searchers=package.searchers or package.loaders
    table.insert(searchers,2,function(name)
        local path=name:gsub('%.','/')
        for _,candidate in ipairs({path..'.lua',path..'/init.lua'}) do
            if fs.getInfo(candidate,'file') then return assert(fs.load(candidate)) end
        end
        return '\n\tno portable Lua module '..name
    end)
    if original.newThread then
        love.thread.newThread=function(input)
            local source,name
            if type(input)=='string' then
                if not input:find('\n',1,true) and fs.getInfo(input,'file') then source=assert(original.read(alias_path(input))); name=input
                else source=input; name='portable-thread' end
            elseif input and input.getString then source=input:getString(); name=input.getFilename and input:getFilename() or 'portable-thread'
            else return original.newThread(input) end
            local patched=transform(source,name)
            local header="local portable_runtime=require('portable_loader.runtime').install(true)\n"
            for alias,path in pairs(aliases) do
                header=header..('portable_runtime.mount_alias(%q,%q)\n'):format(alias,path)
            end
            local data=fs.newFileData(header..patched,name)
            return original.newThread(data)
        end
    end
    installed={engine=engine,compile=compile,log=log,nativefs=nativefs}
    installed.exclude_mods=function(mods) engine:exclude_mods(mods) end
    installed.mount_alias=function(name,path)
        assert(type(name)=='string' and not name:find('/',1,true), 'Invalid virtual mount name')
        path=nativefs.resolve(path):gsub('/+$','')
        assert(original.getInfo(path,'directory'), 'Missing virtual mount source: '..path)
        assert(not aliases[name] or aliases[name]==path, 'Duplicate virtual mount: '..name)
        aliases[name]=path
        return true
    end
    _G.PORTABLE_LOVELY=installed
    -- Threads have independent package.preload tables, and LOVE executes their
    -- entry chunks directly rather than through our compile wrapper. Register
    -- manifest modules before that chunk can require libraries such as json.
    -- Do not use main.lua here: its load_now preflight belongs to the main VM.
    if is_thread then engine:prepare_modules('portable-thread',register) end
    return installed
end
return M
