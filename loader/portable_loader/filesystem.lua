-- Nativefs API backed exclusively by LOVE's virtual filesystem.
-- The save-root prefix represents the merged LOVE namespace, not host IO.
local M={}
function M.new(fs,compile,profiles)
    local save=fs.getSaveDirectory():gsub('\\','/'):gsub('/+$','')
    local source=fs.getSource():gsub('\\','/'):gsub('/+$','')
    local cwd=''
    local function clean(path)
        local out={}
        for part in tostring(path):gsub('\\','/'):gmatch('[^/]+') do
            if part=='..' then if #out==0 then error('Path escapes virtual filesystem: '..path,2) end; table.remove(out)
            elseif part~='.' then out[#out+1]=part end
        end
        return table.concat(out,'/')
    end
    local function resolve(path)
        path=tostring(path):gsub('\\','/')
        for _,prefix in ipairs({save,source}) do
            if path==prefix then return '' end
            if path:sub(1,#prefix+1)==prefix..'/' then return clean(path:sub(#prefix+2)) end
        end
        if path:sub(1,1)=='/' or path:match('^%a:') then error('Host filesystem access is unavailable: '..path,2) end
        return clean((cwd=='' and '' or cwd..'/')..path)
    end
    local function overlay(path) return 'portable_config/'..path end
    local asset_paths={}
    local function asset_path(path)
        -- Loose folders on common Mac/Windows filesystems tolerate different
        -- capitalization; archive paths do not. Limit that compatibility to
        -- mod assets so config files, Lua modules and save identities retain
        -- their existing path semantics.
        if not path:lower():match('^mods/[^/]+/assets/') or fs.getInfo(path) then return path end
        local cached=asset_paths[path]
        if cached and fs.getInfo(cached) then return cached end
        asset_paths[path]=nil
        local parent=''
        for part in path:gmatch('[^/]+') do
            local candidate=(parent=='' and '' or parent..'/')..part
            if fs.getInfo(candidate) then
                parent=candidate
            else
                if parent~='' and not fs.getInfo(parent,'directory') then return path end
                local match
                for _,name in ipairs(fs.getDirectoryItems(parent)) do
                    if name:lower()==part:lower() then
                        -- Do not choose arbitrarily when two assets differ
                        -- only by case. The caller must use the exact name.
                        if match then return path end
                        match=name
                    end
                end
                if not match then return path end
                parent=(parent=='' and '' or parent..'/')..match
            end
        end
        asset_paths[path]=parent
        return parent
    end
    local function selected(path)
        if path:match('^mods/') and fs.getInfo(overlay(path),'file') then return overlay(path) end
        path=asset_path(path)
        if path:match('^mods/') and fs.getInfo(overlay(path),'file') then return overlay(path) end
        return path
    end
    local nfs={}
    function nfs.read(a,b)
        local kind,path=b and a or nil,b or a
        local data,err=fs.read(selected(resolve(path)))
        if not data then return nil,err end
        if kind=='data' then return fs.newFileData(data,resolve(path)),#data end
        return data,#data
    end
    function nfs.write(path,data)
        path=resolve(path)
        if profiles then
            local handled,err=profiles.set_marker(path,true)
            if handled~=nil then return handled,err end
        end
        if path:match('^mods/') then path=overlay(path) end
        local parent=path:match('^(.*)/')
        if parent then local ok,err=fs.createDirectory(parent); if not ok then return false,err end end
        return fs.write(path,data)
    end
    function nfs.append(path,data)
        local previous=nfs.read(path) or ''; return nfs.write(path,previous..data)
    end
    function nfs.getInfo(path,filter)
        local info=fs.getInfo(selected(resolve(path)))
        if info and (not filter or info.type==filter) then return info end
    end
    function nfs.getDirectoryItems(path)
        local items=fs.getDirectoryItems(asset_path(resolve(path))); table.sort(items,function(a,b) return a:lower()<b:lower() end); return items
    end
    function nfs.getDirectoryItemsInfo(path,filter)
        local out={}
        for _,name in ipairs(nfs.getDirectoryItems(path)) do
            local info=nfs.getInfo(path..'/'..name,filter)
            if info then info.name=name; out[#out+1]=info end
        end
        return out
    end
    function nfs.createDirectory(path)
        path=resolve(path); if path:match('^mods/') then path=overlay(path) end
        return fs.createDirectory(path)
    end
    function nfs.remove(path)
        path=resolve(path)
        if profiles then
            local handled,err=profiles.set_marker(path,false)
            if handled~=nil then return handled,err end
        end
        if path:match('^mods/') then path=overlay(path) end
        return fs.remove(path)
    end
    function nfs.getWorkingDirectory() return save..(cwd=='' and '' or '/'..cwd) end
    function nfs.getNormalizedPath(path)
        local relative=resolve(path)
        return save..(relative=='' and '' or '/'..relative)
    end
    function nfs.lines(path)
        local data,err=nfs.read(path)
        if not data then error(err,2) end
        return (data:gsub('\r\n','\n'):gsub('\r','\n')):gmatch('([^\n]*)\n?')
    end
    function nfs.mount()
        return false,'Extract zipped mods into the mods folder before running Lua-natic.'
    end
    function nfs.setWorkingDirectory(path)
        local ok,resolved=pcall(resolve,path)
        if not ok then return false,resolved end
        if resolved~='' and not fs.getInfo(resolved,'directory') then return false,'Directory not found: '..path end
        cwd=resolved; return true
    end
    function nfs.newFileData(path)
        local data,err=nfs.read(path); if not data then return nil,err end
        return fs.newFileData(data,resolve(path))
    end
    function nfs.load(path)
        local data,err=nfs.read(path); if not data then return nil,err end
        return compile(data,'@'..resolve(path))
    end
    nfs.resolve=resolve
    return nfs
end
return M
