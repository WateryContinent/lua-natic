local toml=require('portable_loader.toml')
local regex=require('portable_loader.regex')
local M={}; M.__index=M
local function lines(s)
    local out={}; for line in (s:sub(-1)=='\n' and s or s..'\n'):gmatch('(.-)\n') do out[#out+1]=line end; return out
end
local function trim(s) return s:match('^%s*(.-)%s*$') end
local function glob(s)
    local out={'^'}
    for c in s:gmatch('.') do
        if c=='*' then out[#out+1]='.*' elseif c=='?' then out[#out+1]='.'
        elseif c:match('[%^%$%(%)%%%.%[%]%+%-%?]') then out[#out+1]='%'..c else out[#out+1]=c end
    end
    out[#out+1]='$'; return table.concat(out)
end
local function indent_lines(payload,indent)
    if payload=='' then return '' end
    return indent..payload:gsub('\n(.)','\n'..indent..'%1')
end
local function target_matches(t,name)
    if type(t)=='table' then for _,v in ipairs(t) do if v==name then return true end end; return false end
    return t==name
end
function M.new(fs,log)
    local self=setmetatable({fs=fs,log=log or print,patches={},modules={},vars={},targets={},by_target={},report={},disabled_roots={}},M)
    local function is_metadata(name)
        return name:sub(1,2)=='._' or name=='__MACOSX' or name=='.DS_Store'
    end
    local function discover(dir,root,files)
        local names=fs.getDirectoryItems(dir); table.sort(names,function(a,b) return a:lower()<b:lower() end)
        for _,name in ipairs(names) do
            if not is_metadata(name) then
                local path=dir..'/'..name; local info=fs.getInfo(path)
                if info and info.type=='directory' then discover(path,root,files)
                elseif name:match('%.toml$') then files[#files+1]={path=path,root=root} end
            end
        end
    end
    local mods=fs.getDirectoryItems('mods'); table.sort(mods,function(a,b) return a:lower()<b:lower() end)
    local blacklist={}
    local blocked=fs.read('portable_config/mods/lovely/blacklist.txt') or fs.read('mods/lovely/blacklist.txt') or ''
    for name in blocked:gmatch('[^\r\n]+') do
        if name:sub(1,1)~='#' then blacklist[name]=true end
    end
    local files={}
    for _,name in ipairs(mods) do
        local root='mods/'..name
        if not is_metadata(name) and not blacklist[name] and fs.getInfo(root,'directory') and not fs.getInfo(root..'/.lovelyignore') and name~='lovely' then
            if fs.getInfo(root..'/lovely.toml','file') then files[#files+1]={path=root..'/lovely.toml',root=root} end
            if fs.getInfo(root..'/lovely','directory') then discover(root..'/lovely',root,files) end
        end
    end
    for _,file in ipairs(files) do
        local data=assert(fs.read(file.path))
        data=data:gsub('{{lovely_hack::?patch_dir}}',function() return file.root end)
        local document=toml.parse(data,file.path)
        for k,v in pairs(document.vars or {}) do self.vars[k]=tostring(v) end
        for i,patch in ipairs(document.patches or {}) do
            for kind,spec in pairs(patch) do
                if not ({pattern=true,regex=true,copy=true,module=true})[kind] then error(file.path..': unsupported patch type '..kind) end
                local entry={kind=kind,spec=spec,root=file.root,file=file.path,index=i,order=#self.patches+1,priority=(document.manifest or {}).priority or 0}
                if kind=='regex' then entry.regex=regex.compile(assert(spec.pattern),spec) end
                if kind=='pattern' then
                    entry.pattern={}
                    for _,line in ipairs(lines(assert(spec.pattern))) do
                        local text=trim(line)
                        entry.pattern[#entry.pattern+1]=glob(text)
                        -- An exact line must occur somewhere in the source.
                        -- Use the longest one as a cheap rejection before splitting it.
                        if not text:find('[*?]') and #text>#(entry.literal_hint or '') then
                            entry.literal_hint=text
                        end
                    end
                end
                self.patches[#self.patches+1]=entry
                if kind=='module' then
                    assert(type(spec.name)=='string' and type(spec.source)=='string', 'Module needs name and source: '..file.path)
                    if spec.load_now then assert(type(spec.before)=='string', 'Immediate module needs before: '..file.path) end
                else
                    local target=assert(spec.target, 'Patch needs target: '..file.path)
                    if type(target)=='table' then for _,v in ipairs(target) do self.targets[v]=true end else self.targets[target]=true end
                end
            end
        end
    end
    -- Register all modules before evaluating load_now modules or patching code.
    -- Copies precede priority-ordered pattern/regex patches;
    -- at equal priority patterns precede regex patches, preserving discovery order.
    local stage={module=1,copy=2,pattern=3,regex=3}
    table.sort(self.patches,function(a,b)
        if stage[a.kind]~=stage[b.kind] then return stage[a.kind]<stage[b.kind] end
        if a.priority~=b.priority then return a.priority<b.priority end
        if a.kind~=b.kind then return a.kind=='pattern' end
        return a.order<b.order
    end)
    -- Index after sorting so each file retains exactly the original patch order.
    for _,entry in ipairs(self.patches) do
        if entry.kind=='module' then
            self.modules[#self.modules+1]=entry
        else
        local target=entry.spec.target or entry.spec.before
        local targets=type(target)=='table' and target or {target}
        local seen={}
        for _,name in ipairs(targets) do
            if not seen[name] then
                seen[name]=true
                self.by_target[name]=self.by_target[name] or {}
                table.insert(self.by_target[name],entry)
            end
        end
        end
    end
    self.log('Discovered '..#self.patches..' patches in '..#files..' manifests')
    return self
end
function M:enabled(entry)
    return not self.disabled_roots[entry.root]
end
function M:exclude_mods(mods)
    for _,mod in pairs(mods or {}) do
        if not mod.meta_mod and not mod.lovely_only and not mod.can_load and mod.blacklist_name then
            local root='mods/'..mod.blacklist_name
            self.disabled_roots[root]=true
            self.log('Skipping patches for rejected mod '..tostring(mod.id)..' ('..root..')')
        end
    end
end
function M:prepare_modules(name,register)
    if not register then return end
    if not self.modules_registered then
        self.modules_registered=true
        for _,entry in ipairs(self.modules) do
            if self:enabled(entry) then
                local spec=entry.spec
                register(spec.name,entry.root..'/'..spec.source,spec.source,entry)
            end
        end
    end
    for _,entry in ipairs(self.modules) do
        local spec=entry.spec
        if self:enabled(entry) and spec.load_now and spec.before==name and not entry.evaluated then
            -- Mark before require: compilation of the module re-enters apply.
            entry.evaluated=true
            require(spec.name)
        end
    end
end
function M:pattern(source,entry)
    local spec,patterns=entry.spec,entry.pattern
    if entry.literal_hint and not source:find(entry.literal_hint,1,true) then return source,0 end
    -- Consecutive misses inspect the same source. Reuse its line index and
    -- trimmed text until a successful patch produces a different string.
    local cache=self._line_cache
    if not cache or cache.source~=source then
        local raw,offsets,trimmed,pos=lines(source),{},{},1
        for i,line in ipairs(raw) do
            offsets[i]=pos; pos=pos+#line+1; trimmed[i]=trim(line)
        end
        offsets[#raw+1]=#source+1
        cache={source=source,raw=raw,offsets=offsets,trimmed=trimmed}
        self._line_cache=cache
    end
    local raw,offsets=cache.raw,cache.offsets
    local edits={}; local i=1; local found=0
    while i<=#raw-#patterns+1 do
        local ok=true
        for j,pat in ipairs(patterns) do if not cache.trimmed[i+j-1]:match(pat) then ok=false; break end end
        if ok then
            found=found+1
            if not spec.times or #edits<spec.times then
                local indent=spec.match_indent and raw[i]:match('^[ \t]*') or ''
                local payload=indent_lines(spec.payload or '',indent)
                if payload:sub(-1)~='\n' then payload=payload..'\n' end
                local a,b=offsets[i],offsets[i+#patterns]
                if spec.position=='before' then b=a elseif spec.position=='after' then a=b elseif spec.position~='at' then error('Invalid pattern position') end
                edits[#edits+1]={a,b,payload}
            end
            i=i+#patterns
        else i=i+1 end
    end
    for j=#edits,1,-1 do local e=edits[j]; source=source:sub(1,e[1]-1)..e[3]..source:sub(e[2]) end
    return source,found
end
local function interpolate(text,source,captures)
    local out={}; local p=1
    while p<=#text do
        local at=text:find('$',p,true)
        if not at then out[#out+1]=text:sub(p); break end
        out[#out+1]=text:sub(p,at-1)
        if text:sub(at+1,at+1)=='$' then out[#out+1]='$'; p=at+2
        else
            local key=text:match('^%${([%w_]+)}',at)
            local length
            if key then length=#key+3 else key=text:match('^%$([%w_]+)',at); length=key and #key+1 end
            if key then
                local span=captures[tonumber(key) or key]
                out[#out+1]=span and source:sub(span[1],span[2]-1) or ''; p=at+length
            else out[#out+1]='$'; p=at+1 end
        end
    end
    return table.concat(out)
end
function M:regex_patch(source,entry)
    local spec=entry.spec; local edits={}; local pos=1; local found=0
    while pos<=#source+1 do
        local a,b,captures=regex.find(entry.regex,source,pos)
        if not a then break end
        found=found+1
        if not spec.times or #edits<spec.times then
            local key=(spec.root_capture or '0'):gsub('%$','')
            local span=assert(captures[tonumber(key) or key],'Missing root capture '..key)
            local left,right=span[1],span[2]
            local prepend=interpolate(spec.line_prepend or '',source,captures)
            local payload=interpolate(indent_lines(spec.payload or '',prepend),source,captures)
            if spec.position=='before' then right=left elseif spec.position=='after' then left=right elseif spec.position~='at' then error('Invalid regex position') end
            if payload:sub(1,1):match('[%w_]') and source:sub(left-1,left-1):match('[%w_]') then payload=' '..payload end
            if payload:sub(-1):match('[%w_]') and source:sub(right,right):match('[%w_]') then payload=payload..' ' end
            edits[#edits+1]={left,right,payload}
        end
        pos=math.max(b,a+1)
    end
    for i=#edits,1,-1 do local e=edits[i]; source=source:sub(1,e[1]-1)..e[3]..source:sub(e[2]) end
    return source,found
end
function M:apply(name,source,register)
    name=name:gsub('^@','')
    self:prepare_modules(name,register)
    if not self.targets[name] then return source end
    local clock=love and love.timer and love.timer.getTime or os.clock
    local started=clock()
    local applied=0
    for _,entry in ipairs(self.by_target[name] or {}) do
        local spec=entry.spec
        if self:enabled(entry) and target_matches(spec.target or spec.before,name) then
            local count=0
            if entry.kind=='module' then
                if register then register(spec.name,entry.root..'/'..spec.source,spec.source,entry) end; count=1
            elseif entry.kind=='copy' then
                for _,file in ipairs(spec.sources or {}) do
                    local payload=assert(self.fs.read(entry.root..'/'..file))
                    if spec.position=='append' then source=source..'\n'..payload
                    elseif spec.position=='prepend' then source=payload..'\n'..source else error('Invalid copy position') end
                end
                if spec.payload then source=spec.position=='prepend' and spec.payload..'\n'..source or source..'\n'..spec.payload end
                count=1
            elseif entry.kind=='pattern' then source,count=self:pattern(source,entry)
            else source,count=self:regex_patch(source,entry) end
            self.report[#self.report+1]={file=entry.file,index=entry.index,target=name,kind=entry.kind,matches=count,expected=spec.times}
            if count==0 or spec.times and count~=spec.times then
                self.log('MATCH '..count..' (expected '..tostring(spec.times or 'one or more')..'): '..entry.file..'#'..entry.index..' -> '..name)
            else applied=applied+1 end
        end
    end
    self._line_cache=nil
    source=source:gsub('{{lovely:([%w_]+)}}',function(key) return self.vars[key] or '{{lovely:'..key..'}}' end)
    self.log(('Applied %d patches to %s in %.3fs'):format(applied,name,clock()-started))
    return source
end
return M
