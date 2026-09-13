-- TOML values/tables used by Lovely manifests. No execution of manifest text.
local M = {}
function M.parse(source, filename)
    local s, p, root, current = source:gsub('\r\n', '\n'), 1, {}, nil
    current = root
    local arrays = {}
    local function fail(message)
        local _, line = s:sub(1, p):gsub('\n', '')
        error((filename or 'TOML') .. ':' .. (line + 1) .. ': ' .. message, 0)
    end
    local function skip()
        while true do
            local _, e = s:find('^%s+', p)
            if e then p = e + 1 end
            if s:sub(p,p) == '#' then p = (s:find('\n',p,true) or #s) + 1 else break end
        end
    end
    local function utf8(n)
        if n < 128 then return string.char(n) end
        if n < 2048 then return string.char(192+math.floor(n/64),128+n%64) end
        if n < 65536 then return string.char(224+math.floor(n/4096),128+math.floor(n/64)%64,128+n%64) end
        if n <= 1114111 then return string.char(240+math.floor(n/262144),128+math.floor(n/4096)%64,128+math.floor(n/64)%64,128+n%64) end
        fail('invalid Unicode escape')
    end
    local function quoted()
        local q = s:sub(p,p)
        local triple = s:sub(p,p+2) == q:rep(3)
        local delimiter = triple and q:rep(3) or q
        p = p + #delimiter
        if triple and s:sub(p,p) == '\n' then p=p+1 end
        local out = {}
        while p <= #s do
            if s:sub(p,p+#delimiter-1) == delimiter then
                if triple then
                    local extra=0
                    while extra<2 and s:sub(p+#delimiter+extra,p+#delimiter+extra)==q do extra=extra+1 end
                    out[#out+1]=q:rep(extra); p=p+extra
                end
                p=p+#delimiter; return table.concat(out)
            end
            local c=s:sub(p,p); p=p+1
            if c == '\\' and q == '"' then
                c=s:sub(p,p); p=p+1
                local escapes={b='\b',t='\t',n='\n',f='\f',r='\r',['"']='"',['\\']='\\'}
                if escapes[c] then out[#out+1]=escapes[c]
                elseif c == 'u' or c == 'U' then
                    local count=c=='u' and 4 or 8
                    local hex=s:sub(p,p+count-1)
                    if #hex~=count or hex:find('[^%x]') then fail('invalid Unicode escape') end
                    out[#out+1]=utf8(tonumber(hex,16)); p=p+count
                elseif triple and c:match('%s') then
                    while s:sub(p,p):match('%s') do p=p+1 end
                else fail('invalid escape \\'..c) end
            else out[#out+1]=c end
        end
        fail('unterminated string')
    end
    local function keypath()
        local keys={}
        while true do
            while s:sub(p,p):match('[ \t]') do p=p+1 end
            local c=s:sub(p,p)
            if c=='"' or c=="'" then keys[#keys+1]=quoted()
            else
                local key=s:match('^([%w_%-]+)',p)
                if not key then fail('expected key') end
                keys[#keys+1]=key; p=p+#key
            end
            while s:sub(p,p):match('[ \t]') do p=p+1 end
            if s:sub(p,p)~='.' then return keys end
            p=p+1
        end
    end
    local value
    value=function()
        skip()
        local c=s:sub(p,p)
        if c=='"' or c=="'" then return quoted() end
        if c=='[' then
            p=p+1; local out={}; skip()
            while s:sub(p,p)~=']' do
                out[#out+1]=value(); skip()
                if s:sub(p,p)==',' then p=p+1; skip()
                elseif s:sub(p,p)~=']' then fail('expected comma or ]') end
            end
            p=p+1; return out
        end
        if c=='{' then
            p=p+1; local out={}; skip()
            while s:sub(p,p)~='}' do
                local keys=keypath()
                if s:sub(p,p)~='=' then fail('expected =') end
                p=p+1; local t=out
                for i=1,#keys-1 do t[keys[i]]=t[keys[i]] or {}; t=t[keys[i]] end
                t[keys[#keys]]=value(); skip()
                if s:sub(p,p)==',' then p=p+1; skip()
                elseif s:sub(p,p)~='}' then fail('expected comma or }') end
            end
            p=p+1; return out
        end
        local token=s:match('^([^%s,%]%}#]+)',p)
        if not token then fail('expected value') end
        p=p+#token
        if token=='true' then return true elseif token=='false' then return false end
        if token=='inf' or token=='+inf' then return math.huge end
        if token=='-inf' then return -math.huge end
        local n=tonumber((token:gsub('_','')))
        if n then return n end
        fail('unsupported value '..token)
    end
    skip()
    while p<=#s do
        if s:sub(p,p)=='[' then
            local array=s:sub(p,p+1)=='[['
            p=p+(array and 2 or 1)
            local keys=keypath()
            local close=array and ']]' or ']'
            if s:sub(p,p+#close-1)~=close then fail('bad table header') end
            p=p+#close
            current=root
            for i,key in ipairs(keys) do
                if i==#keys and array then
                    current[key]=current[key] or {}; local list=current[key]
                    arrays[list]=true; list[#list+1]={}; current=list[#list]
                else
                    current[key]=current[key] or {}; current=current[key]
                    if arrays[current] then current=current[#current] end
                end
            end
        else
            local keys=keypath()
            if s:sub(p,p)~='=' then fail('expected =') end
            p=p+1; local t=current
            for i=1,#keys-1 do t[keys[i]]=t[keys[i]] or {}; t=t[keys[i]] end
            if t[keys[#keys]]~=nil then fail('duplicate key '..keys[#keys]) end
            t[keys[#keys]]=value()
        end
        skip()
    end
    return root
end
return M
